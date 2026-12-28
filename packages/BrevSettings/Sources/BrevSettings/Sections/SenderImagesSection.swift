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

#if canImport(Contacts)
import Contacts
#endif

/// Where Brev may look for a picture of a sender. Without any source it draws initials.
struct SenderImagesSection: View {
    @StoredSettings private var sources: AvatarPrivacySettings
    private let showsSenderImages: Bool

    init(settingsStore: SettingsPersistenceStore = .standard) {
        showsSenderImages = settingsStore.mailboxViewSettings().showSenderAvatars
        _sources = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.senderImages.title) {
            SettingsGroupStack {
                if !showsSenderImages {
                    SettingsFootnote(String(
                        localized: "Sender images are hidden. Turn them on under Appearance to use these choices.",
                        bundle: .module
                    ))
                }
                SettingsGroup(subtitle: settingsText(
                    mac: String(localized: "Brev draws the sender's initials when no source has an image.", bundle: .module),
                    phone: String(
                        localized: "Contacts photos are looked up on this device. Gravatar gets a SHA-256 hash of the sender's address. BIMI logos and favicons come from the sender's domain. Brev draws the sender's initials when no source has an image.",
                        bundle: .module
                    )
                )) {
                    source(
                        String(localized: "Use Contacts photos", bundle: .module),
                        note: String(localized: "Looks up sender photos locally on this device.", bundle: .module),
                        \.useContacts
                    )
                    source(
                        String(localized: "Use Gravatar", bundle: .module),
                        note: String(localized: "Sends a SHA-256 hash of the sender address to gravatar.com.", bundle: .module),
                        \.useGravatar
                    )
                    source(
                        String(localized: "Use BIMI logos", bundle: .module),
                        note: String(localized: "Allows DNS lookups for sender-domain BIMI records.", bundle: .module),
                        \.useBIMI
                    )
                    source(
                        String(localized: "Use domain favicons", bundle: .module),
                        note: String(localized: "Allows fetching icons from sender domains during sync.", bundle: .module),
                        \.useFavicon
                    )
                }
                SettingsButtonRow {
                    SettingsButton(String(localized: "Clear cached avatars", bundle: .module)) {
                        Task { await AvatarResolver.shared.clearCache() }
                    }
                }
            }
        }
    }

    private func source(
        _ title: String,
        note: String,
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
            isEnabled: showsSenderImages
        )
    }

    private func apply(turnedOnContacts: Bool) {
        let preferences = sources.avatarPreferences
        Task {
            await AvatarResolver.shared.updatePreferences(preferences)
            guard turnedOnContacts, await mayReadContacts() else { return }
            // Senders looked up without access are cached with initials for a week.
            await AvatarResolver.shared.clearCache()
        }
    }

    /// Asks for access to Contacts unless the person has answered before.
    private func mayReadContacts() async -> Bool {
        #if canImport(Contacts)
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            _ = try? await CNContactStore().requestAccess(for: .contacts)
        }
        return CNContactStore.authorizationStatus(for: .contacts) == .authorized
        #else
        return false
        #endif
    }
}
