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

/// What Brev does with mail on its own, and the senders it treats in their own way.
struct RulesOverviewSection: View {
    @StoredSettings private var followUps: FollowUpSettings
    @StoredSettings private var vipSenders: VIPSenderSettings
    @StoredSettings private var trustedSenders: RemoteContentPolicy
    @StoredSettings private var blockedSenders: BlockedSendersSettings

    init(settingsStore: SettingsPersistenceStore = .standard) {
        _followUps = StoredSettings(settingsStore)
        _vipSenders = StoredSettings(settingsStore)
        _trustedSenders = StoredSettings(settingsStore)
        _blockedSenders = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(title: SettingsPage.rules.title) {
            SettingsGroupStack {
                SettingsGroup {
                    // The mail service has rules too, so a count of Brev's own would mislead.
                    SettingsNavigationRow(
                        SettingsSubpage.mailRules.title,
                        subtitle: String(localized: "Sort, label and move mail automatically", bundle: .module),
                        to: .mailRules
                    )
                    SettingsNavigationRow(
                        SettingsSubpage.followUps.title,
                        value: settingsCount(followUps.activeReminders.count),
                        to: .followUps
                    )
                }
                SettingsGroup(title: String(localized: "Senders", bundle: .module)) {
                    SettingsNavigationRow(
                        SettingsSubpage.vipSenders.title,
                        value: settingsCount(vipSenders.senders.count),
                        to: .vipSenders
                    )
                    SettingsNavigationRow(
                        SettingsSubpage.trustedSenders.title,
                        subtitle: String(localized: "Images always load", bundle: .module),
                        value: settingsCount(
                            trustedSenders.allowedSenderEntries.count + trustedSenders.allowedDomainEntries.count
                        ),
                        to: .trustedSenders
                    )
                    SettingsNavigationRow(
                        SettingsSubpage.blockedSenders.title,
                        value: settingsCount(blockedSenders.blockedEmails.count),
                        to: .blockedSenders
                    )
                }
            }
        }
        // The pages below this one and the message header change the counts.
        .onAppear {
            $followUps.reload()
            $vipSenders.reload()
            $trustedSenders.reload()
            $blockedSenders.reload()
        }
    }
}
