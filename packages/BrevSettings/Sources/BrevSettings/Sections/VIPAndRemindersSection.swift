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

struct VIPAndRemindersSection: View {
    @Environment(\.brevTheme) private var theme
    private let settingsStore: SettingsPersistenceStore
    @State private var vipSettings: VIPSenderSettings
    @State private var followUpSettings: FollowUpSettings
    @State private var newVIPEmail = ""
    @State private var isAddingVIP = false
    @State private var vipErrorMessage: String?

    init(settingsStore: SettingsPersistenceStore = .standard) {
        self.settingsStore = settingsStore
        _vipSettings = State(initialValue: settingsStore.vipSenderSettings())
        _followUpSettings = State(initialValue: settingsStore.followUpSettings())
    }

    var body: some View {
        SectionScaffold(
            title: String(localized: "VIP & Reminders", bundle: .module),
            subtitle: String(
                localized: "Mark senders as VIP to find their messages quickly. Set follow-up reminders on individual messages.",
                bundle: .module
            )
        ) {
            SettingsGroupStack {
                vipSendersGroup
                #if os(iOS)
                BlockedSendersSettingsGroup(settingsStore: settingsStore)
                #endif
                followUpGroup
            }
        }
    }

    // MARK: - VIP senders

    private var vipSendersGroup: some View {
        SettingsGroup(
            title: String(localized: "VIP senders", bundle: .module),
            subtitle: String(localized: "Messages from VIP senders appear in the VIP smart view.", bundle: .module),
            symbolName: "star"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                if vipSettings.senders.isEmpty {
                    Text("No VIP senders yet.", bundle: .module)
                        .brevFont(.body)
                        .foregroundStyle(theme.textSecondary.color)
                } else {
                    SettingsList(vipSettings.senders) { sender in
                        VIPSenderRow(sender: sender) {
                            removeVIP(email: sender.email)
                        }
                    }
                }

                HStack(spacing: BrevSpacing.sm) {
                    if isAddingVIP {
                        TextField("email@example.com", text: $newVIPEmail)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { confirmAddVIP() }
                        SettingsButton(String(localized: "Add", bundle: .module), style: .secondary) { confirmAddVIP() }
                        SettingsButton(String(localized: "Cancel", bundle: .module), style: .tertiary) {
                            isAddingVIP = false
                            newVIPEmail = ""
                            vipErrorMessage = nil
                        }
                    } else {
                        SettingsButton(
                            String(localized: "Add VIP sender", bundle: .module),
                            systemImage: SettingsButton.addSymbol,
                            style: .secondary
                        ) {
                            isAddingVIP = true
                        }
                        Spacer(minLength: 0)
                    }
                }

                if let vipErrorMessage {
                    Text(vipErrorMessage)
                        .brevFont(.caption)
                        .foregroundStyle(theme.danger.color)
                }

                SettingsInfoCallout(
                    symbolName: "info.circle",
                    message: String(
                        localized: "VIP senders are saved on this device, and in iCloud if you sync preferences. You can also mark a sender as VIP from the message header.",
                        bundle: .module
                    ),
                    tone: .info
                )
            }
        }
    }

    // MARK: - Follow-up reminders

    private var followUpGroup: some View {
        SettingsGroup(
            title: String(localized: "Follow-up reminders", bundle: .module),
            subtitle: String(localized: "Set reminders directly from the message reading pane or context menu.", bundle: .module),
            symbolName: "clock.badge.exclamationmark"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                let active = followUpSettings.activeReminders
                if active.isEmpty {
                    Text("No active follow-up reminders.", bundle: .module)
                        .brevFont(.body)
                        .foregroundStyle(theme.textSecondary.color)
                } else {
                    SettingsList(active) { reminder in
                        FollowUpReminderRow(reminder: reminder) {
                            completeReminder(id: reminder.id)
                        } onDismiss: {
                            dismissReminder(id: reminder.id)
                        }
                    }
                }

                SettingsInfoCallout(
                    symbolName: "info.circle",
                    message: String(
                        localized: "Follow-up reminders are saved on this device, and in iCloud if you sync preferences. They are never sent to the mail server.",
                        bundle: .module
                    ),
                    tone: .info
                )
            }
        }
    }

    // MARK: - Actions

    private func confirmAddVIP() {
        let trimmed = newVIPEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            vipErrorMessage = String(localized: "Email address cannot be empty.", bundle: .module)
            return
        }
        guard trimmed.contains("@") else {
            vipErrorMessage = String(localized: "Enter a valid email address.", bundle: .module)
            return
        }
        vipSettings.add(VIPSender(email: trimmed))
        settingsStore.save(vipSettings)
        newVIPEmail = ""
        isAddingVIP = false
        vipErrorMessage = nil
    }

    private func removeVIP(email: String) {
        vipSettings.remove(email: email)
        settingsStore.save(vipSettings)
    }

    private func completeReminder(id: FollowUpReminder.ID) {
        followUpSettings.complete(id: id)
        settingsStore.save(followUpSettings)
        NotificationCenter.default.post(name: .brevFollowUpDidChange, object: nil)
    }

    private func dismissReminder(id: FollowUpReminder.ID) {
        followUpSettings.dismiss(id: id)
        settingsStore.save(followUpSettings)
        NotificationCenter.default.post(name: .brevFollowUpDidChange, object: nil)
    }
}

// MARK: - Row components

private struct VIPSenderRow: View {
    @Environment(\.brevTheme) private var theme
    let sender: VIPSender
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "star.fill")
                .foregroundStyle(theme.warning.color)
                .font(.system(size: 12))
                .settingsListSymbol()

            VStack(alignment: .leading, spacing: 2) {
                if let displayName = sender.displayName, !displayName.isEmpty {
                    Text(displayName)
                        .settingsListTitle()
                        .foregroundStyle(theme.textPrimary.color)
                    Text(sender.email)
                        .settingsListDetail()
                        .foregroundStyle(theme.textTertiary.color)
                } else {
                    Text(sender.email)
                        .settingsListTitle()
                        .foregroundStyle(theme.textPrimary.color)
                }
            }

            Spacer()

            #if os(iOS)
            SettingsButton(String(localized: "Remove", bundle: .module), style: .tertiary) { onRemove() }
            #else
            SettingsDeleteButton(
                label: String(localized: "Remove \(sender.email)", bundle: .module),
                action: onRemove
            )
            #endif
        }
        #if os(iOS)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .background(theme.bgSecondary.color)
        .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
        #endif
    }
}

private struct FollowUpReminderRow: View {
    @Environment(\.brevTheme) private var theme
    let reminder: FollowUpReminder
    let onComplete: () -> Void
    let onDismiss: () -> Void

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    #if os(macOS)
    private var detail: String {
        let created = (reminder.noReplyMetadata?.sentAt ?? reminder.createdAt).formatted(date: .abbreviated, time: .omitted)
        return reminder.isAutomaticNoReply
            ? String(localized: "No reply yet to a message you sent \(created)", bundle: .module)
            : String(localized: "Reminder set \(created)", bundle: .module)
    }
    #endif

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: reminder.isDue() ? "clock.badge.exclamationmark" : "clock")
                .foregroundStyle(reminder.isDue() ? theme.warning.color : theme.textTertiary.color)
                .font(.system(size: 12))
                .settingsListSymbol()

            VStack(alignment: .leading, spacing: 2) {
                #if os(macOS)
                // A reminder stores no subject, so the dates tell them apart.
                Text(verbatim: Self.dateFormatter.string(from: reminder.dueAt))
                    .settingsListTitle()
                    .foregroundStyle(reminder.isDue() ? theme.warning.color : theme.textPrimary.color)
                Text(detail)
                    .settingsListDetail()
                    .foregroundStyle(theme.textSecondary.color)
                #else
                Text("Message \(String(reminder.messageID.prefix(8)))…", bundle: .module)
                    .settingsListTitle()
                    .foregroundStyle(theme.textPrimary.color)
                Text("Due: \(Self.dateFormatter.string(from: reminder.dueAt))", bundle: .module)
                    .settingsListDetail()
                    .foregroundStyle(reminder.isDue() ? theme.warning.color : theme.textSecondary.color)
                #endif
            }

            Spacer()

            SettingsButton(String(localized: "Done", bundle: .module), style: .secondary) { onComplete() }
            SettingsButton(String(localized: "Dismiss", bundle: .module), style: .tertiary) { onDismiss() }
        }
        #if os(iOS)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .background(theme.bgSecondary.color)
        .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
        #endif
    }
}
