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
/// not offered, and the badge rows are found under their iPhone names.
enum SettingsSearchPlatformAdjustment {
    /// Titles with no iPhone counterpart: mail import and Mac-only groups.
    private static var macOnlyTitles: Set<String> {
        [
            String(localized: "Command-line agents", bundle: .module),
            String(localized: "Reading pane", bundle: .module),
            String(localized: "Import mail", bundle: .module),
            String(localized: "Single-key shortcuts", bundle: .module),
            String(localized: "Keyboard", bundle: .module),
            String(localized: "New mail", bundle: .module),
            String(localized: "Dock badge", bundle: .module),
            String(localized: "Background mail", bundle: .module),
            String(localized: "Keep checking mail in the background", bundle: .module),
            String(localized: "Open Brev at login", bundle: .module),
            String(localized: "Show new-mail drop-down panel", bundle: .module)
        ]
    }

    /// Applies the iPhone adjustments to a section's searchable titles.
    static func iOSTitles(from titles: [String]) -> [String] {
        let dockBadge = String(localized: "Show dock badge", bundle: .module)
        let badgeCounts = String(localized: "Badge counts", bundle: .module)
        let hidden = macOnlyTitles
        return titles.compactMap { title in
            if title == dockBadge { return String(localized: "App icon badge", bundle: .module) }
            if title == badgeCounts { return String(localized: "App badge", bundle: .module) }
            return hidden.contains(title) ? nil : title
        }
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
                String(localized: "Defaults", bundle: .module),
                String(localized: "Message format", bundle: .module),
                String(localized: "Quoted text", bundle: .module),
                String(localized: "Check spelling while typing", bundle: .module),
                String(localized: "Send safety", bundle: .module),
                String(localized: "Attachment reminder", bundle: .module),
                String(localized: "External recipient warning", bundle: .module),
                String(localized: "Undo send delay", bundle: .module),
                String(localized: "Recipient suggestions", bundle: .module),
                String(localized: "Use Contacts app", bundle: .module),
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
        case .autoReply: return [
                String(localized: "Auto-Reply", bundle: .module),
                String(localized: "Vacation responder", bundle: .module),
                String(localized: "Send automatic reply", bundle: .module),
                String(localized: "Repeats on weekdays", bundle: .module),
            ]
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
                String(localized: "Security", bundle: .module),
                String(localized: "Message security", bundle: .module),
                settingsText(
                    mac: String(localized: "Signing and encryption", bundle: .module),
                    phone: String(localized: "Compose defaults", bundle: .module)
                ),
                String(localized: "Enable S/MIME", bundle: .module),
                String(localized: "Prefer signing", bundle: .module),
                String(localized: "Prefer encryption", bundle: .module),
                SecuritySection.certificatesTitle,
                String(localized: "Import and export preferences", bundle: .module),
                String(localized: "S/MIME export format", bundle: .module),
                SecuritySection.privateKeysTitle,
                SecuritySection.replaceTitle,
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
                String(localized: "Agent access", bundle: .module),
                String(localized: "Access for AI agents", bundle: .module),
                String(localized: "Allow local agents to access mail", bundle: .module),
                String(localized: "Allowed accounts", bundle: .module),
                String(localized: "What agents can do", bundle: .module),
                String(localized: "Connect an agent", bundle: .module),
                String(localized: "Activity log", bundle: .module),
            ]
        case .notifications: return [
                String(localized: "Notifications", bundle: .module),
                String(localized: "Enable notifications", bundle: .module),
                String(localized: "New mail", bundle: .module),
                String(localized: "Show new-mail drop-down panel", bundle: .module),
                String(localized: "Dock badge", bundle: .module),
                String(localized: "Show dock badge", bundle: .module),
                String(localized: "Badge counts", bundle: .module),
                String(localized: "Notification sound", bundle: .module),
                String(localized: "Alert tone", bundle: .module),
                String(localized: "Show message previews", bundle: .module),
                String(localized: "Accounts", bundle: .module),
                String(localized: "Badge", bundle: .module),
                String(localized: "Sound", bundle: .module),
                String(localized: "Background mail", bundle: .module),
                String(localized: "Keep checking mail in the background", bundle: .module),
                String(localized: "Open Brev at login", bundle: .module),
                String(localized: "Sign-in codes and links", bundle: .module),
                String(localized: "Quiet hours", bundle: .module),
                String(localized: "Enable quiet hours", bundle: .module),
                String(localized: "Starts at", bundle: .module),
                String(localized: "Ends at", bundle: .module),
            ]
        case .updates: return [
                String(localized: "Updates", bundle: .module),
                String(localized: "Automatic updates", bundle: .module),
                String(localized: "Update checks", bundle: .module),
                String(localized: "Version type", bundle: .module),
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
        if controlTitle == String(localized: "Open Brev at login", bundle: .module) {
            return String(localized: "Keep checking mail in the background", bundle: .module)
        }
        return controlTitle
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
