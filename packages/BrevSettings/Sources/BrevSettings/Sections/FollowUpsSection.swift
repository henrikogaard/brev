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

import BrevDesign
import BrevThemes
import SwiftUI

/// The messages someone asked to be reminded about.
struct FollowUpsSection: View {
    @StoredSettings private var settings: FollowUpSettings

    init(settingsStore: SettingsPersistenceStore = .standard) {
        _settings = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.followUps.title) {
            SettingsGroup(subtitle: String(
                localized: "Set a reminder from an open message or its menu. Reminders are never sent to the mail server.",
                bundle: .module
            )) {
                let reminders = settings.activeReminders
                if reminders.isEmpty {
                    SettingsEmptyRow(String(localized: "No active follow-up reminders.", bundle: .module))
                }
                SettingsList(reminders) { reminder in
                    FollowUpReminderRow(reminder: reminder) {
                        change { $0.complete(id: reminder.id) }
                    } onDismiss: {
                        change { $0.dismiss(id: reminder.id) }
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .brevFollowUpDidChange)) { _ in $settings.reload() }
    }

    private func change(_ change: (inout FollowUpSettings) -> Void) {
        $settings.update(change)
        NotificationCenter.default.post(name: .brevFollowUpDidChange, object: nil)
    }
}

private struct FollowUpReminderRow: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    let reminder: FollowUpReminder
    let onComplete: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                // A reminder stores no subject, so the dates tell them apart.
                Text(verbatim: text(for: reminder.dueAt, time: .shortened))
                    .settingsListTitle()
                    .foregroundStyle(reminder.isDue() ? theme.warning.color : theme.textPrimary.color)
                Text(verbatim: detail)
                    .settingsListDetail()
                    .foregroundStyle(theme.textSecondary.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SettingsButton(String(localized: "Done", bundle: .module), action: onComplete)
            SettingsButton(String(localized: "Dismiss", bundle: .module), style: .tertiary, action: onDismiss)
        }
    }

    private var detail: String {
        let created = text(for: reminder.noReplyMetadata?.sentAt ?? reminder.createdAt, time: .omitted)
        return reminder.isAutomaticNoReply
            ? String(localized: "No reply yet to a message you sent \(created)", bundle: .module)
            : String(localized: "Reminder set \(created)", bundle: .module)
    }

    private func text(for date: Date, time: Date.FormatStyle.TimeStyle) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: time, locale: locale, timeZone: timeZone))
    }
}
