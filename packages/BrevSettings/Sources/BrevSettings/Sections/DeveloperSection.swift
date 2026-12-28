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
    static let demoTitle = String(localized: "Demo mailbox", bundle: .module)
    static let exampleTitle = String(localized: "Example extension", bundle: .module)

    private let settingsStore: SettingsPersistenceStore
    private let actions: DeveloperSettingsActions
    @State private var settings: DeveloperSettings

    init(
        settingsStore: SettingsPersistenceStore,
        actions: DeveloperSettingsActions
    ) {
        self.settingsStore = settingsStore
        self.actions = actions
        _settings = State(initialValue: settingsStore.developerSettings())
    }

    var body: some View {
        SectionScaffold(title: String(localized: "Developer", bundle: .module)) {
            SettingsGroupStack {
                SettingsGroup(title: "", subtitle: "", symbolName: "hammer") {
                    SettingsRowStack {
                        SettingsToggleRow(
                            symbolName: "shippingbox",
                            title: Self.demoTitle,
                            subtitle: String(
                                localized: "Shows sample mail instead of your accounts. Brev restarts.",
                                bundle: .module
                            ),
                            isOn: demoModeBinding,
                            alwaysExplains: true
                        )
                        SettingsToggleRow(
                            symbolName: "puzzlepiece.extension",
                            title: Self.exampleTitle,
                            subtitle: String(localized: "Appears the next time Brev opens.", bundle: .module),
                            isOn: showExamplePluginBinding,
                            alwaysExplains: true
                        )
                    }
                }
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
