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

import BrevThemes
import SwiftUI

/// Keeps Brev's settings the same on the user's devices through iCloud.
struct PreferenceSyncSection: View {
    @Environment(\.brevTheme) private var theme
    @State private var settings: PreferenceSyncSettings
    private let settingsStore: SettingsPersistenceStore

    init(settingsStore: SettingsPersistenceStore) {
        self.settingsStore = settingsStore
        _settings = State(initialValue: settingsStore.preferenceSyncSettings())
    }

    static let switchTitle = String(localized: "Sync settings with iCloud", bundle: .module)

    var body: some View {
        SectionScaffold(title: SettingsSection.preferenceSync.title) {
            SettingsGroup(title: "", subtitle: settingsText(mac: "", phone: note), symbolName: "icloud") {
                SettingsRowStack {
                    SettingsToggleRow(
                        symbolName: "icloud",
                        title: Self.switchTitle,
                        subtitle: String(
                            localized: "Signatures, templates, VIP and blocked senders, Smart Views, pinned and snoozed mail, reminders, inbox tabs, and your choices for writing and the sidebar. Never the mail itself, accounts or passwords.",
                            bundle: .module
                        ),
                        isOn: isOn,
                        alwaysExplains: true
                    )
                    #if os(macOS)
                    if !note.isEmpty {
                        Text(verbatim: note)
                            .settingsListDetail()
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .settingsStackedControl()
                    }
                    #endif
                }
            }
        }
    }

    private var note: String {
        guard settings.isICloudSyncEnabled else { return "" }
        return String(
            localized: "A change can take a few minutes to reach your other devices. Turning this off only stops this device.",
            bundle: .module
        )
    }

    private var isOn: Binding<Bool> {
        Binding(
            get: { settings.isICloudSyncEnabled },
            set: { newValue in
                settings.isICloudSyncEnabled = newValue
                settingsStore.save(settings)
            }
        )
    }
}
