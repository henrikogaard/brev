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

/// The people Brev remembers from earlier mail, to look through and to forget.
struct RecentRecipientsPage: View {
    @State private var recipients: [RecentRecipient]
    @State private var filter = ""
    @State private var isConfirming = false
    private let store: RecentRecipientStore

    init(settingsStore: SettingsPersistenceStore = .standard) {
        let store = RecentRecipientStore(defaults: settingsStore.defaults)
        self.store = store
        _recipients = State(initialValue: store.allRecipients())
    }

    private static let filterTitle = String(localized: "Find a person", bundle: .module)
    private static let removeAllTitle = String(localized: "Remove All", bundle: .module)
    /// A short list is read faster than it is filtered.
    private static let filterThreshold = 8
    /// More rows than anyone reads; the rest are found by their name.
    private static let rowLimit = 100

    private var matches: [RecentRecipient] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? recipients : recipients.filter {
            $0.email.localizedStandardContains(query) || $0.displayName?.localizedStandardContains(query) == true
        }
    }

    var body: some View {
        SectionScaffold(
            title: SettingsSubpage.recentRecipients.title,
            subtitle: String(
                localized: "Brev suggests them in To, Cc and Bcc. The list stays on this device, and the Contacts app is never changed.",
                bundle: .module
            )
        ) {
            SettingsListGroup { rows } actions: {
                if !recipients.isEmpty { removeAllButton }
            }
        }
        #if os(iOS)
        .searchable(text: $filter, prompt: Text(verbatim: Self.filterTitle))
        #endif
    }

    @ViewBuilder
    private var rows: some View {
        let matches = matches
        #if os(macOS)
        // The field stays while something is written in it, also when the list gets short.
        if recipients.count > Self.filterThreshold || !filter.isEmpty {
            BrevSearchField(text: $filter, prompt: Self.filterTitle)
        }
        #endif
        if matches.isEmpty {
            SettingsEmptyRow(
                recipients.isEmpty
                    ? String(localized: "No recent recipients.", bundle: .module)
                    : String(localized: "No matching people", bundle: .module)
            )
        }
        SettingsList(Array(matches.prefix(Self.rowLimit))) { recipient in
            SettingsItemRow(
                title: recipient.displayName ?? recipient.email,
                detail: recipient.displayName == nil ? "" : recipient.email,
                deleteTitle: String(localized: "Remove", bundle: .module),
                onDelete: {
                    store.remove(email: recipient.email)
                    recipients = store.allRecipients()
                }
            )
        }
        if matches.count > Self.rowLimit {
            SettingsEmptyRow(
                String(localized: "These are the \(Self.rowLimit) newest. Search to find the others.", bundle: .module)
            )
        }
    }

    private var removeAllButton: some View {
        SettingsButton(
            String(localized: "removeAll.action", defaultValue: "Remove All…", bundle: .module),
            style: settingsDestructiveStyle
        ) { isConfirming = true }
            .settingsConfirmation(
                String(localized: "Remove all recent recipients?", bundle: .module),
                confirm: Self.removeAllTitle,
                isPresented: $isConfirming
            ) {
                store.removeAll()
                recipients = []
                filter = ""
            }
    }
}
