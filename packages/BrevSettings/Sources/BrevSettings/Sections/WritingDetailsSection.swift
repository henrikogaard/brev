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
import SwiftUI

/// Where the quoted text goes, and the names Brev suggests while someone fills in To, Cc and Bcc.
struct WritingDetailsSection: View {
    @StoredSettings private var settings: ComposeSettings
    @StoredSettings private var suggestions: RecipientSuggestionSettings
    @State private var recentCount = 0
    @State private var contacts: ContactsAccess

    private let recentRecipients: RecentRecipientStore

    /// - Parameter contacts: Whether the system lets Brev read Contacts; tests give a fixed answer.
    init(settingsStore: SettingsPersistenceStore = .standard, contacts: ContactsAccess? = nil) {
        recentRecipients = RecentRecipientStore(defaults: settingsStore.defaults)
        _settings = StoredSettings(settingsStore)
        _suggestions = StoredSettings(settingsStore)
        _contacts = State(initialValue: contacts ?? ContactsAccess())
    }

    // Shared with settings search, which scrolls to a row by its title.
    static let quoteTitle = String(localized: "Quoted text", bundle: .module)
    static let contactsTitle = String(localized: "Suggest people from Contacts", bundle: .module)

    var body: some View {
        SectionScaffold(title: SettingsSubpage.writingDetails.title) {
            SettingsGroupStack {
                SettingsGroup {
                    SettingsPickerRow(
                        title: Self.quoteTitle,
                        subtitle: String(localized: "Where the original message goes in a reply.", bundle: .module),
                        selection: $settings.quotePlacement
                    ) {
                        ForEach(ComposeQuotePlacement.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
                    }
                }
                peopleGroup
            }
        }
        // The page below this one changes the count.
        .onAppear { recentCount = recentRecipients.allRecipients().count }
        .onReturnToApp { contacts.refresh() }
    }

    private static let contactsNote = String(
        localized: "Brev reads the Contacts app but never changes it.", bundle: .module
    )

    private var peopleGroup: some View {
        SettingsGroup(
            title: String(localized: "Suggested recipients", bundle: .module), subtitle: settingsPhoneNote(Self.contactsNote)
        ) {
            SettingsToggleRow(
                title: Self.contactsTitle,
                subtitle: Self.contactsNote,
                // Only the switch asks for access, never the composer.
                isOn: $suggestions.useAppleContacts.onSet { isOn in
                    if isOn { Task { await contacts.request() } }
                }
            )
            if suggestions.useAppleContacts { ContactsAccessNotice(access: contacts) }
            SettingsNavigationRow(
                SettingsSubpage.recentRecipients.title, value: settingsCount(recentCount), to: .recentRecipients
            )
        }
    }
}
