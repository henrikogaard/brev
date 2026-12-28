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

/// The senders that matter most, the ones that are kept out, and the messages
/// the user wants to come back to.
struct VIPAndRemindersSection: View {
    private let settingsStore: SettingsPersistenceStore
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    @State private var senders: VIPSenderSettings
    @State private var blocked: BlockedSendersSettings
    @State private var followUps: FollowUpSettings
    /// The messages behind the reminders, read from the mail on this device.
    @State private var messages: [FollowUpReminder.ID: MessageHeader] = [:]
    @State private var isAddingVIP = false

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        backendProvider: @escaping @MainActor (BrevAccount.ID) -> (any MailBackend)? = { _ in nil }
    ) {
        self.settingsStore = settingsStore
        self.backendProvider = backendProvider
        _senders = State(initialValue: settingsStore.vipSenderSettings())
        _blocked = State(initialValue: BlockedSendersSettings.load(from: settingsStore.defaults))
        _followUps = State(initialValue: settingsStore.followUpSettings())
    }

    static let title = String(localized: "Senders & Reminders", bundle: .module)
    static let vipTitle = String(localized: "VIP senders", bundle: .module)
    static let blockedTitle = String(localized: "Blocked senders", bundle: .module)
    static let remindersTitle = String(localized: "Follow-up reminders", bundle: .module)

    var body: some View {
        SectionScaffold(title: Self.title) {
            SettingsGroupStack {
                vipGroup
                blockedGroup
                remindersGroup
            }
        }
        .task(id: followUps.activeReminders.map(\.id)) { await loadMessages() }
        .sheet(isPresented: $isAddingVIP) {
            VIPSenderEditor(onCancel: { isAddingVIP = false }, onSave: { sender in
                senders.add(sender)
                settingsStore.save(senders)
                isAddingVIP = false
            })
        }
    }

    private var vipGroup: some View {
        SettingsGroup(
            title: Self.vipTitle,
            subtitle: String(localized: "Mail from them is gathered in the VIP Smart View.", bundle: .module),
            symbolName: "star"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                if !senders.senders.isEmpty {
                    SettingsList(senders.senders) { sender in
                        let name = sender.displayName ?? ""
                        SettingsItemRow(
                            title: name.isEmpty ? sender.email : name,
                            detail: name.isEmpty ? "" : sender.email,
                            deleteTitle: String(localized: "Remove", bundle: .module),
                            onDelete: {
                                senders.remove(email: sender.email)
                                settingsStore.save(senders)
                            }
                        )
                    }
                }
                SettingsButtonRow {
                    SettingsButton(
                        String(localized: "addVIPSender.action", defaultValue: "Add VIP Sender…", bundle: .module),
                        systemImage: SettingsButton.addSymbol
                    ) { isAddingVIP = true }
                }
            }
        }
    }

    private var blockedGroup: some View {
        SettingsGroup(
            title: Self.blockedTitle,
            subtitle: String(
                localized: "Mail from them is kept out of your lists. Block a sender from a message.",
                bundle: .module
            ),
            symbolName: "nosign"
        ) {
            if blocked.blockedEmails.isEmpty {
                SettingsEmptyNote(String(localized: "No blocked senders.", bundle: .module))
            } else {
                SettingsList(blocked.blockedEmails, id: \.self) { email in
                    SettingsItemRow(
                        title: email,
                        trailing: {
                            SettingsButton(String(localized: "Unblock", bundle: .module), style: .tertiary) {
                                blocked.unblock(email)
                                blocked.save(to: settingsStore.defaults)
                            }
                            .fixedSize()
                        }
                    )
                }
            }
        }
    }

    private var remindersGroup: some View {
        SettingsGroup(
            title: Self.remindersTitle,
            subtitle: String(localized: "Set one from a message you want to come back to.", bundle: .module),
            symbolName: "clock"
        ) {
            if followUps.activeReminders.isEmpty {
                SettingsEmptyNote(String(localized: "No reminders.", bundle: .module))
            } else {
                SettingsList(followUps.activeReminders) { reminder in
                    SettingsItemRow(
                        title: title(of: reminder),
                        detail: detail(of: reminder),
                        trailing: {
                            SettingsButton(String(localized: "Done", bundle: .module), style: .tertiary) {
                                followUps.complete(id: reminder.id)
                                settingsStore.save(followUps)
                                NotificationCenter.default.post(name: .brevFollowUpDidChange, object: nil)
                            }
                            .fixedSize()
                        }
                    )
                }
            }
        }
    }

    // MARK: Reminders

    /// The message's subject, or what kind of reminder it is when the message
    /// is not on this device.
    private func title(of reminder: FollowUpReminder) -> String {
        if let subject = messages[reminder.id]?.subject, !subject.isEmpty { return subject }
        return reminder.isAutomaticNoReply
            ? String(localized: "No reply yet", bundle: .module)
            : String(localized: "Message to follow up", bundle: .module)
    }

    private func detail(of reminder: FollowUpReminder) -> String {
        let due = reminder.dueAt.formatted(date: .abbreviated, time: .shortened)
        let person: String? = messages[reminder.id].flatMap { header in
            if reminder.isAutomaticNoReply { return nil }
            return header.from.name?.isEmpty == false ? header.from.name : header.from.email
        }
        let kind = reminder.isAutomaticNoReply && messages[reminder.id] != nil
            ? String(localized: "No reply yet", bundle: .module)
            : nil
        return [due, person ?? kind].compactMap(\.self).joined(separator: " · ")
    }

    /// Reads only what is already on this device. A reminder does not store the
    /// subject, because it can be synced through iCloud.
    private func loadMessages() async {
        for reminder in followUps.activeReminders where messages[reminder.id] == nil {
            guard let accountID = reminder.accountID, let folderID = reminder.folderID,
                  let provider = backendProvider(accountID)?.extensionService(CachedMessageHeaderProviding.self)
            else { continue }
            messages[reminder.id] = await provider.cachedMessageHeader(messageID: reminder.messageID, folderID: folderID)
        }
    }
}

/// The dialog or sheet that adds one VIP sender.
private struct VIPSenderEditor: View {
    @State private var email = ""
    @State private var name = ""
    let onCancel: () -> Void
    let onSave: (VIPSender) -> Void

    private var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isAddress: Bool {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty } && !address.contains(where: \.isWhitespace)
    }

    var body: some View {
        SettingsEditorFrame(
            title: String(localized: "Add VIP Sender", bundle: .module),
            systemImage: "star",
            width: 420,
            canSave: isAddress,
            onCancel: onCancel,
            onSave: {
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                onSave(VIPSender(email: address, displayName: name.isEmpty ? nil : name))
            }
        ) {
            SettingsEditorField(String(localized: "Email address", bundle: .module)) {
                SettingsEditorTextField(
                    label: String(localized: "Email address", bundle: .module),
                    text: $email,
                    prompt: "name@example.com"
                )
                #if os(iOS)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            }
            SettingsEditorField(String(localized: "Name (optional)", bundle: .module)) {
                SettingsEditorTextField(label: String(localized: "Name", bundle: .module), text: $name)
            }
        }
    }
}
