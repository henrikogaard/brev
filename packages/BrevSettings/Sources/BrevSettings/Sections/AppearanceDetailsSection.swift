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

/// The looks most people leave as they are: fonts, transparency and small
/// things in the lists.
struct AppearanceDetailsSection: View {
    @Environment(\.brevTheme) private var theme
    @AppStorage private var unifiedTitlebar: Bool
    @StoredSettings private var mailbox: MailboxViewSettings
    @StoredSettings private var folders: FolderPreferences
    @StoredSettings private var window: WindowAppearancePreferences
    @State private var isResetConfirmationPresented = false

    private let settingsStore: SettingsPersistenceStore

    init(settingsStore: SettingsPersistenceStore = .standard) {
        self.settingsStore = settingsStore
        _unifiedTitlebar = AppStorage(
            wrappedValue: true, AppearancePreferenceKey.transparentMainTitlebar, store: settingsStore.defaults
        )
        _mailbox = StoredSettings(settingsStore)
        _folders = StoredSettings(settingsStore)
        _window = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.appearanceDetails.title) {
            SettingsGroupStack {
                FontSectionSettings(settingsStore: settingsStore)
                if AppearanceControlsPolicy.current.showsWindowTranslucencyControls {
                    WindowAppearanceControls(
                        preferences: Binding(get: { window }, set: { choice in $window.update { $0 = choice } }),
                        unifiedTitlebar: $unifiedTitlebar
                    )
                }
                listsGroup
                resetRow
            }
        }
    }

    private var listsGroup: some View {
        SettingsGroup(title: String(localized: "Lists", bundle: .module)) {
            SettingsToggleRow(
                title: String(localized: "Show arrival time", bundle: .module),
                subtitle: String(localized: "Use time for today's mail and date plus time for older mail.", bundle: .module),
                isOn: $mailbox.showAbsoluteArrivalTime
            )
            SettingsPickerRow(
                title: String(localized: "Folder statistics", bundle: .module),
                subtitle: String(localized: "Counts at the bottom of the message list.", bundle: .module),
                selection: folderStatistics
            ) {
                Text("Off", bundle: .module).tag(MailboxFolderStatsDetail?.none)
                ForEach(MailboxFolderStatsDetail.allCases) { detail in
                    Text(detail.title).tag(MailboxFolderStatsDetail?.some(detail))
                }
            }
            SettingsToggleRow(
                title: String(localized: "Sidebar icons", bundle: .module),
                isOn: $folders.showIcons
            )
        }
    }

    /// Whether the statistics show, and how much they say, as one choice.
    private var folderStatistics: Binding<MailboxFolderStatsDetail?> {
        Binding(
            get: { mailbox.showFolderStats ? mailbox.folderStatsDetail : nil },
            set: { detail in
                $mailbox.update {
                    $0.showFolderStats = detail != nil
                    if let detail { $0.folderStatsDetail = detail }
                }
            }
        )
    }

    // MARK: - Reset

    private var resetRow: some View {
        #if os(iOS)
        SettingsGroup(subtitle: resetMessage) { resetButton }
        #else
        SettingsButtonRow { resetButton }
        #endif
    }

    private var resetButton: some View {
        SettingsButton(
            String(localized: "Reset to Defaults", bundle: .module),
            style: settingsResetStyle
        ) {
            isResetConfirmationPresented = true
        }
        .help(resetMessage)
        .confirmationDialog(
            String(localized: "Reset appearance to defaults?", bundle: .module),
            isPresented: $isResetConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Reset Appearance", bundle: .module), role: .destructive, action: resetToDefaults)
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text(resetMessage)
        }
    }

    private var settingsResetStyle: BrevButtonStyle {
        #if os(iOS)
        .destructive
        #else
        .secondary
        #endif
    }

    private var resetMessage: String {
        settingsText(
            mac: String(
                localized: "Restores the default themes, accent, window style, text size, density, and fonts.",
                bundle: .module
            ),
            phone: String(localized: "Restores the default themes, accent, and fonts.", bundle: .module)
        )
    }

    /// Saving the theme tells every window to load it again.
    private func resetToDefaults() {
        AppearanceReset.apply(to: settingsStore)
        $window.reload()
        $mailbox.reload()
    }
}
