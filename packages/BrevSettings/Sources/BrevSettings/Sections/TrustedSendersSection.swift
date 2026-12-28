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
import SwiftUI

/// The senders and domains whose images always load, with a way to take each off the list.
struct TrustedSendersSection: View {
    @StoredSettings private var policy: RemoteContentPolicy

    init(settingsStore: SettingsPersistenceStore = .standard) {
        _policy = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.trustedSenders.title) {
            SettingsGroup(subtitle: String(
                localized: "Images from these always load. You add a sender or a domain from a message with blocked images.",
                bundle: .module
            )) {
                if !policy.hasAllowlistEntries {
                    SettingsEmptyRow(String(
                        localized: "No senders or domains are allowed to load remote content automatically.",
                        bundle: .module
                    ))
                }
                SettingsList(policy.allowedSenderEntries, id: \.self) { sender in
                    row(sender, detail: String(localized: "Sender", bundle: .module)) {
                        $policy.update { $0.revoke(senderEmail: sender) }
                    }
                }
                SettingsList(policy.allowedDomainEntries, id: \.self) { domain in
                    row(domain, detail: String(localized: "Domain", bundle: .module)) {
                        $policy.update { $0.revoke(domain: domain) }
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: RemoteContentPolicy.didChangeNotification)) { _ in
            $policy.reload()
        }
    }

    private func row(_ title: String, detail: String, remove: @escaping () -> Void) -> some View {
        SettingsSenderRow(
            title: title,
            detail: detail,
            removeLabel: String(localized: "Stop allowing images from \(title)", bundle: .module),
            remove: remove
        )
    }
}
