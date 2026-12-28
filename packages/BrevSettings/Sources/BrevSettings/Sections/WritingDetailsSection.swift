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

#if canImport(Contacts)
import Contacts
#endif

/// Where the quoted text goes, and the names Brev suggests while someone fills in To, Cc and Bcc.
struct WritingDetailsSection: View {
    @StoredSettings private var settings: ComposeSettings
    @StoredSettings private var suggestions: RecipientSuggestionSettings
    @State private var recentRecipients: [RecentRecipient]
    @State private var showsRecentRecipients = false

    private let recentRecipientStore: RecentRecipientStore

    init(settingsStore: SettingsPersistenceStore = .standard) {
        let recentRecipientStore = RecentRecipientStore(defaults: settingsStore.defaults)
        self.recentRecipientStore = recentRecipientStore
        _settings = StoredSettings(settingsStore)
        _suggestions = StoredSettings(settingsStore)
        _recentRecipients = State(initialValue: recentRecipientStore.allRecipients())
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.writingDetails.title) {
            SettingsGroupStack {
                SettingsGroup {
                    SettingsPickerRow(
                        title: String(localized: "Quoted text", bundle: .module),
                        subtitle: String(localized: "Where the original message goes in a reply.", bundle: .module),
                        selection: $settings.quotePlacement
                    ) {
                        ForEach(ComposeQuotePlacement.allCases, id: \.self) { placement in
                            Text(placement.title).tag(placement)
                        }
                    }
                }
                suggestionsGroup
            }
        }
        .onAppear { recentRecipients = recentRecipientStore.allRecipients() }
    }

    private var suggestionsGroup: some View {
        SettingsGroup(
            title: String(localized: "Recipient suggestions", bundle: .module),
            subtitle: settingsText(
                mac: String(
                    localized: "Recent recipients are stored only in Brev on this device. Removing one never changes the Contacts app.",
                    bundle: .module
                ),
                phone: String(
                    localized: "Brev reads Apple Contacts but never changes them. Recent recipients are stored only in Brev on this device.",
                    bundle: .module
                )
            )
        ) {
            SettingsToggleRow(
                title: String(localized: "Use Contacts app", bundle: .module),
                subtitle: String(localized: "Brev reads Apple Contacts but never changes them.", bundle: .module),
                isOn: $suggestions.useAppleContacts.onSet { if $0 { requestContactsAccess() } }
            )
            SettingsDisclosureRow(
                title: String(localized: "Recent recipients", bundle: .module),
                count: recentRecipients.count,
                isExpanded: $showsRecentRecipients
            )
            .disabled(recentRecipients.isEmpty)
            if showsRecentRecipients, !recentRecipients.isEmpty {
                SettingsList(recentRecipients) { recipient in
                    recentRecipientRow(recipient)
                }
                SettingsButton(
                    String(localized: "Clear recent recipients", bundle: .module), style: .destructive
                ) {
                    recentRecipientStore.removeAll()
                    recentRecipients = []
                }
            }
        }
    }

    private func recentRecipientRow(_ recipient: RecentRecipient) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            SettingsRowLabel(
                title: recipient.displayName ?? recipient.email,
                subtitle: recipient.displayName == nil ? "" : recipient.email
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            SettingsIconButton(
                systemName: "trash",
                label: String(localized: "Remove \(recipient.email) from recent recipients", bundle: .module),
                isDestructive: true
            ) {
                recentRecipientStore.remove(email: recipient.email)
                recentRecipients = recentRecipientStore.allRecipients()
            }
        }
    }

    /// Only the switch asks for access, never the composer.
    private func requestContactsAccess() {
        #if canImport(Contacts)
        guard CNContactStore.authorizationStatus(for: .contacts) == .notDetermined else { return }
        Task { _ = try? await CNContactStore().requestAccess(for: .contacts) }
        #endif
    }
}
