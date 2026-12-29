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

/// The messages someone asked to be reminded about.
struct FollowUpsSection: View {
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @StoredSettings private var settings: FollowUpSettings
    /// The messages behind the reminders, read from the mail on this device.
    @State private var messages: [FollowUpReminder.ID: MessageHeader] = [:]
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        backendProvider: @escaping @MainActor (BrevAccount.ID) -> (any MailBackend)? = { _ in nil }
    ) {
        _settings = StoredSettings(settingsStore)
        self.backendProvider = backendProvider
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.followUps.title) {
            SettingsGroup(subtitle: String(
                localized: "You set a reminder from a message you want to come back to. Your mail server doesn't see them.",
                bundle: .module
            )) {
                if settings.activeReminders.isEmpty {
                    SettingsEmptyRow(String(localized: "No reminders.", bundle: .module))
                }
                SettingsList(settings.activeReminders) { reminder in
                    SettingsItemRow(title: title(of: reminder), detail: detail(of: reminder)) {
                        SettingsButton(String(localized: "Done", bundle: .module)) { complete(reminder) }
                            .fixedSize()
                    }
                }
            }
        }
        .task(id: settings.activeReminders.map(\.id)) { await loadMessages() }
        .onReceive(NotificationCenter.default.publisher(for: .brevFollowUpDidChange)) { _ in $settings.reload() }
    }

    private func complete(_ reminder: FollowUpReminder) {
        $settings.update { $0.complete(id: reminder.id) }
        NotificationCenter.default.post(name: .brevFollowUpDidChange, object: nil)
    }

    /// The message's subject, or what kind of reminder it is when the message
    /// is not on this device.
    private func title(of reminder: FollowUpReminder) -> String {
        if let subject = messages[reminder.id]?.subject, !subject.isEmpty { return subject }
        return reminder.isAutomaticNoReply
            ? String(localized: "No reply yet", bundle: .module)
            : String(localized: "Message to follow up", bundle: .module)
    }

    /// When the reminder comes, and who the message is from.
    private func detail(of reminder: FollowUpReminder) -> String {
        let due = reminder.dueAt.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: timeZone)
        )
        guard let header = messages[reminder.id] else { return due }
        let about = reminder.isAutomaticNoReply
            ? String(localized: "No reply yet", bundle: .module)
            : header.from.name.flatMap { $0.isEmpty ? nil : $0 } ?? header.from.email
        return due + " · " + about
    }

    /// Reads only what is already on this device. A reminder does not store the
    /// subject, because it can be synced through iCloud.
    private func loadMessages() async {
        for reminder in settings.activeReminders where messages[reminder.id] == nil {
            guard let accountID = reminder.accountID, let folderID = reminder.folderID,
                  let provider = backendProvider(accountID)?.extensionService(CachedMessageHeaderProviding.self)
            else { continue }
            messages[reminder.id] = await provider.cachedMessageHeader(messageID: reminder.messageID, folderID: folderID)
        }
    }
}
