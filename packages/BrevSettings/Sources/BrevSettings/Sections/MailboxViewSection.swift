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
import BrevDesign
import BrevThemes
import SwiftUI

/// How conversations and the message list are arranged, and the person's own
/// ways to look at their mail.
struct MailboxViewSection: View {
    @StoredSettings private var settings: MailboxViewSettings
    @StoredSettings private var classification: InboxClassificationSettings
    @StoredSettings private var folders: FolderPreferences
    @State private var smartViewCount = 0
    @State private var profileCount = 0

    private let settingsStore: SettingsPersistenceStore
    /// iPhone and iPad choose a profile in the mailbox list instead.
    private let showsProfiles: Bool

    init(settingsStore: SettingsPersistenceStore = .standard, showsProfiles: Bool = false) {
        self.settingsStore = settingsStore
        self.showsProfiles = showsProfiles
        _settings = StoredSettings(settingsStore)
        _classification = StoredSettings(settingsStore)
        _folders = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(title: SettingsPage.mailboxes.title) {
            SettingsGroupStack {
                conversationGroup
                listGroup
                viewsGroup
            }
        }
        // The pages below this one change what these rows say.
        .onAppear {
            $folders.reload()
            smartViewCount = settingsStore.smartMailboxSettings().orderedEntries.count(where: \.isEnabled)
            profileCount = MailProfileStorage.load(from: settingsStore.defaults).count
        }
    }

    private var conversationGroup: some View {
        SettingsGroup {
            SettingsToggleRow(
                title: String(localized: "Group conversations", bundle: .module),
                isOn: $settings.groupByThread
            )
            SettingsPickerRow(
                title: String(localized: "Conversation order", bundle: .module),
                selection: $settings.threadMessageOrder
            ) {
                ForEach(MailboxThreadOrder.allCases) { order in
                    Text(order.title).tag(order)
                }
            }
            SettingsToggleRow(
                title: String(localized: "Show message formatting", bundle: .module),
                subtitle: String(
                    localized: "Colors, tables and layout as the sender made them. Turn off to read plain text.",
                    bundle: .module
                ),
                isOn: $settings.useRichRenderer
            )
        }
    }

    private var listGroup: some View {
        SettingsGroup(
            title: String(localized: "Message list", bundle: .module),
            subtitle: settingsPhoneNote(classification.mode.subtitle)
        ) {
            SettingsPickerRow(
                title: String(localized: "Sort by", bundle: .module),
                selection: $settings.sortOrder
            ) {
                ForEach(MailboxSortOrder.allCases) { order in
                    Text(order.title).tag(order)
                }
            }
            SettingsToggleRow(
                title: String(localized: "Group by date", bundle: .module),
                isOn: $settings.groupByDate
            )
            SettingsPickerRow(
                title: String(localized: "Inbox classification", bundle: .module),
                subtitle: classification.mode.subtitle,
                selection: $classification.mode
            ) {
                ForEach(InboxClassificationMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
        }
    }

    private var viewsGroup: some View {
        SettingsGroup(title: String(localized: "Your own views", bundle: .module)) {
            SettingsNavigationRow(
                SettingsSubpage.smartViews.title,
                subtitle: String(localized: "Saved searches in the sidebar", bundle: .module),
                value: settingsCount(smartViewCount),
                to: .smartViews
            )
            if showsProfiles {
                SettingsNavigationRow(
                    SettingsSubpage.profiles.title,
                    subtitle: String(localized: "Switch between sets of mailboxes", bundle: .module),
                    value: settingsCount(profileCount),
                    to: .profiles
                )
            }
            SettingsNavigationRow(
                SettingsSubpage.sidebarFolders.title,
                value: settingsCount(SidebarFoldersSection.shownCount(folders)),
                to: .sidebarFolders
            )
        }
    }
}

/// Which standard folders the sidebar shows, in every mailbox. Single folders
/// are chosen under each account.
struct SidebarFoldersSection: View {
    private struct Entry: Identifiable {
        let role: FolderRole
        let symbolName: String
        let title: String
        let isShown: WritableKeyPath<FolderPreferences, Bool>
        var id: String { title }
    }

    @StoredSettings private var folders: FolderPreferences

    init(settingsStore: SettingsPersistenceStore = .standard) {
        _folders = StoredSettings(settingsStore)
    }

    /// How many of the standard folders show.
    static func shownCount(_ folders: FolderPreferences) -> Int {
        entries.count { folders[keyPath: $0.isShown] }
    }

    private static var entries: [Entry] {
        [
            Entry(
                role: .starred,
                symbolName: "flag",
                title: String(localized: "Starred", bundle: .module),
                isShown: \.showStarred
            ),
            Entry(
                role: .snoozed,
                symbolName: "clock",
                title: String(localized: "Snoozed", bundle: .module),
                isShown: \.showSnoozed
            ),
            Entry(
                role: .scheduled, symbolName: "calendar.badge.clock",
                title: String(localized: "Scheduled", bundle: .module), isShown: \.showScheduled
            ),
            Entry(
                role: .allMail,
                symbolName: "tray.full",
                title: String(localized: "All mail", bundle: .module),
                isShown: \.showAllMail
            ),
            Entry(
                role: .archive,
                symbolName: "archivebox",
                title: String(localized: "Archive", bundle: .module),
                isShown: \.showArchive
            ),
            Entry(
                role: .spam,
                symbolName: "exclamationmark.octagon",
                title: String(localized: "Spam", bundle: .module),
                isShown: \.showSpam
            ),
            Entry(role: .trash, symbolName: "trash", title: String(localized: "Trash", bundle: .module), isShown: \.showTrash)
        ]
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.sidebarFolders.title) {
            SettingsGroup(subtitle: String(
                localized: "Applies to every mailbox. Choose single folders on the page of each account.",
                bundle: .module
            )) {
                ForEach(Self.entries) { entry in
                    SettingsToggleRow(
                        symbolName: entry.symbolName,
                        title: entry.title,
                        isOn: Binding(
                            get: { folders[keyPath: entry.isShown] },
                            set: { isShown in $folders.update { $0[keyPath: entry.isShown] = isShown } }
                        ),
                        category: MailIdentityColorPolicy.category(for: entry.role)
                    )
                }
            }
        }
    }
}
