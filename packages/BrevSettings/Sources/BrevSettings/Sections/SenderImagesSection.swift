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

import BrevAvatars
import BrevDesign
import SwiftUI

/// Where Brev may look for a picture of a sender. Without any, it draws initials.
struct SenderImagesSection: View {
    @StoredSettings private var sources: AvatarPrivacySettings
    @StoredSettings private var mailbox: MailboxViewSettings
    @State private var contacts: ContactsAccess

    static let contactsTitle = String(localized: "Photos from Contacts", bundle: .module)
    static let gravatarTitle = String(localized: "Gravatar", bundle: .module)
    static let logosTitle = String(localized: "Company logos (BIMI)", bundle: .module)
    static let websiteTitle = String(localized: "Website icons", bundle: .module)
    static let deleteTitle = String(localized: "Delete Saved Pictures", bundle: .module)

    static let gravatarNote = String(
        localized: "Asks gravatar.com, with the address in scrambled form.", bundle: .module
    )

    init(settingsStore: SettingsPersistenceStore = .standard, contacts: ContactsAccess? = nil) {
        _contacts = State(initialValue: contacts ?? ContactsAccess())
        _sources = StoredSettings(settingsStore)
        _mailbox = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.senderImages.title) {
            SettingsGroupStack {
                SettingsGroup(subtitle: settingsText(
                    mac: String(localized: "Brev shows initials when it finds no picture.", bundle: .module),
                    phone: String(
                        localized: "Contacts is looked up on this device. Gravatar gets the address in scrambled form. Logos and icons come from the sender's domain. Brev shows initials when it finds no picture.",
                        bundle: .module
                    )
                )) {
                    if !mailbox.showSenderAvatars { hiddenNotice }
                    source(Self.contactsTitle, String(localized: "Looked up on this device.", bundle: .module), \.useContacts)
                    if mailbox.showSenderAvatars, sources.useContacts { ContactsAccessNotice(access: contacts) }
                    source(Self.gravatarTitle, Self.gravatarNote, \.useGravatar)
                    source(
                        Self.logosTitle,
                        String(localized: "Asks the domain the message came from.", bundle: .module),
                        \.useBIMI
                    )
                    source(
                        Self.websiteTitle, String(localized: "Asks the sender's website.", bundle: .module), \.useFavicon
                    )
                }
                SettingsActionGroup {
                    SettingsButton(Self.deleteTitle) { Task { await AvatarResolver.shared.clearCache() } }
                }
            }
        }
    }

    private var hiddenNotice: some View {
        BrevInlineStatus(
            message: String(localized: "Pictures of senders are hidden.", bundle: .module),
            tone: .info,
            actionTitle: String(localized: "Show Pictures", bundle: .module),
            onAction: { $mailbox.update { $0.showSenderAvatars = true } }
        )
        .settingsStatusPlacement()
    }

    private func source(
        _ title: String,
        _ note: String,
        _ choice: WritableKeyPath<AvatarPrivacySettings, Bool>
    ) -> some View {
        SettingsToggleRow(
            title: title,
            subtitle: note,
            isOn: Binding(
                get: { sources[keyPath: choice] },
                set: { isOn in
                    let usedContacts = sources.useContacts
                    $sources.update { $0[keyPath: choice] = isOn }
                    apply(turnedOnContacts: !usedContacts && sources.useContacts)
                }
            ),
            isEnabled: mailbox.showSenderAvatars
        )
    }

    private func apply(turnedOnContacts: Bool) {
        let preferences = sources.avatarPreferences
        Task {
            await AvatarResolver.shared.updatePreferences(preferences)
            guard turnedOnContacts, await contacts.request() else { return }
            // Senders looked up without access are cached with initials for a week.
            await AvatarResolver.shared.clearCache()
        }
    }
}
