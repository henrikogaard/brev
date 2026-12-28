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

/// The senders whose mail is filtered out, with a way to let each back in.
///
/// Senders are blocked from the message header. This list is the way back.
struct BlockedSendersSection: View {
    @StoredSettings private var settings: BlockedSendersSettings

    init(settingsStore: SettingsPersistenceStore = .standard) {
        _settings = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.blockedSenders.title) {
            SettingsGroup(subtitle: String(
                localized: "Mail from them is kept out of your lists. You block a sender from a message.",
                bundle: .module
            )) {
                if settings.blockedEmails.isEmpty {
                    SettingsEmptyRow(String(localized: "No blocked senders.", bundle: .module))
                }
                SettingsList(settings.blockedEmails, id: \.self) { email in
                    SettingsItemRow(title: email) {
                        SettingsButton(String(localized: "Unblock", bundle: .module)) {
                            $settings.update { $0.unblock(email) }
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BlockedSendersSettings.Key.didChangeNotification)) { _ in
            $settings.reload()
        }
    }
}
