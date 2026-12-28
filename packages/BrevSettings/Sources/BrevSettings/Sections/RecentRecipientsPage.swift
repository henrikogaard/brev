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

/// The people Brev remembers from earlier mail, to look through and to forget.
struct RecentRecipientsPage: View {
    @Environment(\.brevTheme) private var theme
    @State private var filter = ""
    @State private var isConfirming = false

    let recipients: [RecentRecipient]
    let onRemove: (RecentRecipient) -> Void
    let onRemoveAll: () -> Void
    #if os(macOS)
    let onClose: () -> Void
    #endif

    private static let filterTitle = String(localized: "Find a person", bundle: .module)
    private static let removeAllTitle = String(localized: "Remove All", bundle: .module)
    private static let note = String(
        localized: "Brev suggests them in To, Cc and Bcc. The list stays on this device, and the Contacts app is never changed.",
        bundle: .module
    )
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

    @ViewBuilder
    private var rows: some View {
        let matches = matches
        if matches.isEmpty {
            SettingsEmptyNote(String(localized: "No matching people", bundle: .module))
        } else {
            SettingsList(Array(matches.prefix(Self.rowLimit))) { recipient in
                SettingsItemRow(
                    title: recipient.displayName ?? recipient.email,
                    detail: recipient.displayName == nil ? "" : recipient.email,
                    deleteTitle: String(localized: "Remove", bundle: .module),
                    onDelete: { onRemove(recipient) }
                )
            }
            if matches.count > Self.rowLimit {
                SettingsEmptyNote(
                    String(localized: "These are the \(Self.rowLimit) newest. Search to find the others.", bundle: .module)
                )
            }
        }
    }

    #if os(macOS)
    var body: some View {
        BrevDialog(ComposeSection.recentTitle, systemImage: "clock.arrow.circlepath", onClose: onClose) {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                Text(verbatim: Self.note)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: BrevSpacing.sm) {
                    if recipients.count > Self.filterThreshold {
                        BrevTextField(Self.filterTitle, text: $filter, prompt: Self.filterTitle)
                    } else {
                        Spacer(minLength: 0)
                    }
                    SettingsButton(removeAllAsks) { isConfirming = true }
                }
                rows
            }
        }
        .brevDialogSize(width: 480)
        .settingsConfirmation(question, confirm: Self.removeAllTitle, isPresented: $isConfirming, action: onRemoveAll)
    }
    #else
    var body: some View {
        Form {
            Group {
                Section { rows } footer: {
                    Text(verbatim: Self.note)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Section {
                    SettingsButton(removeAllAsks, style: .destructive) { isConfirming = true }
                        .settingsConfirmation(
                            question, confirm: Self.removeAllTitle, isPresented: $isConfirming, action: onRemoveAll
                        )
                }
            }
            .listRowBackground(theme.bgPrimary.color)
        }
        .settingsFormChrome()
        .searchable(text: $filter, prompt: Text(verbatim: Self.filterTitle))
        .navigationTitle(ComposeSection.recentTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
    #endif

    private var removeAllAsks: String {
        String(localized: "removeAll.action", defaultValue: "Remove All…", bundle: .module)
    }

    private var question: String {
        String(localized: "Remove all recent recipients?", bundle: .module)
    }
}
