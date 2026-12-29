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

struct DeveloperSection: View {
    private let settingsStore: SettingsPersistenceStore
    private let actions: DeveloperSettingsActions
    @State private var settings: DeveloperSettings

    static let demoTitle = String(localized: "Demo mailbox", bundle: .module)
    static let pluginTitle = String(localized: "Example plugin", bundle: .module)

    init(
        settingsStore: SettingsPersistenceStore,
        actions: DeveloperSettingsActions
    ) {
        self.settingsStore = settingsStore
        self.actions = actions
        _settings = State(initialValue: settingsStore.developerSettings())
    }

    var body: some View {
        SectionScaffold(title: SettingsPage.developer.title) {
            SettingsGroup(subtitle: settingsPhoneNote(String(
                localized: "Brev starts again when you turn the demo mailbox on or off. The example plugin shows the next time Brev starts.",
                bundle: .module
            ))) {
                SettingsToggleRow(
                    title: Self.demoTitle,
                    subtitle: String(
                        localized: "Shows made-up mail instead of your accounts. Brev starts again.",
                        bundle: .module
                    ),
                    isOn: demoModeBinding
                )
                SettingsToggleRow(
                    title: Self.pluginTitle,
                    subtitle: String(localized: "Shows the next time Brev starts.", bundle: .module),
                    isOn: showExamplePluginBinding
                )
            }
        }
    }

    private var showExamplePluginBinding: Binding<Bool> {
        Binding(
            get: { settings.showExamplePlugin },
            set: { isEnabled in
                guard settings.showExamplePlugin != isEnabled else { return }
                settings.showExamplePlugin = isEnabled
                settingsStore.save(settings)
            }
        )
    }

    private var demoModeBinding: Binding<Bool> {
        Binding(
            get: { settings.demoModeEnabled },
            set: { isEnabled in
                guard settings.demoModeEnabled != isEnabled else { return }
                settings.demoModeEnabled = isEnabled
                settingsStore.save(settings)
                Task { @MainActor in
                    await actions.applyDemoMode(isEnabled)
                }
            }
        )
    }
}
