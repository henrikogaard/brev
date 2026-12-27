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

/// The senders whose mail is filtered out, with a way to let each back in. The
/// Mac shows it under Privacy, iPhone and iPad beside the VIP senders.
///
/// Senders are blocked from the message header. This list is the way back.
struct BlockedSendersSettingsGroup: View {
    @Environment(\.brevTheme) private var theme
    @State private var settings: BlockedSendersSettings
    private let settingsStore: SettingsPersistenceStore

    init(settingsStore: SettingsPersistenceStore = .standard) {
        self.settingsStore = settingsStore
        _settings = State(initialValue: BlockedSendersSettings.load(from: settingsStore.defaults))
    }

    var body: some View {
        SettingsGroup(
            title: String(localized: "Blocked senders", bundle: .module),
            subtitle: String(localized: "Messages from these senders are filtered out of your mailbox.", bundle: .module),
            symbolName: "nosign"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                if settings.blockedEmails.isEmpty {
                    #if os(macOS)
                    SettingsInfoCallout(
                        symbolName: "nosign",
                        message: String(localized: "No blocked senders.", bundle: .module),
                        tone: .info
                    )
                    #else
                    Text("No blocked senders.", bundle: .module)
                        .brevFont(.body)
                        .foregroundStyle(theme.textSecondary.color)
                    #endif
                } else {
                    SettingsList(settings.blockedEmails, id: \.self) { email in
                        BlockedSenderRow(email: email) {
                            unblockSender(email: email)
                        }
                    }
                }

                SettingsInfoCallout(
                    symbolName: "info.circle",
                    message: String(
                        localized: "Block a sender from the message header. The list is saved on this device, and in iCloud if you sync preferences.",
                        bundle: .module
                    ),
                    tone: .info
                )
            }
        }
    }

    private func unblockSender(email: String) {
        settings.unblock(email)
        settings.save(to: settingsStore.defaults)
    }
}

private struct BlockedSenderRow: View {
    @Environment(\.brevTheme) private var theme
    let email: String
    let onUnblock: () -> Void

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "nosign")
                .foregroundStyle(theme.danger.color)
                .font(.system(size: 12))
                .settingsListSymbol()
            Text(email)
                .settingsListTitle()
                .foregroundStyle(theme.textPrimary.color)
            Spacer()
            SettingsButton(String(localized: "Unblock", bundle: .module), style: .tertiary) { onUnblock() }
        }
        #if os(iOS)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .background(theme.bgSecondary.color)
        .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
        #endif
    }
}
