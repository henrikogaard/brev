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

/// Downloads mail that has not been opened yet, so search finds its text. Off
/// until the user turns it on, because it uses the connection by itself.
struct RecentMailSearchGroup: View {
    @Environment(\.brevTheme) private var theme
    @State private var settings: BackgroundIndexingSettings
    private let settingsStore: SettingsPersistenceStore
    private let statusModel: BackgroundIndexingStatusModel?
    private let now: Date

    /// Creates the group.
    /// - Parameters:
    ///   - settingsStore: Where the choices are kept.
    ///   - statusModel: How the download is going; without one there is no status line.
    ///   - now: What "2 minutes ago" is counted from.
    init(
        settingsStore: SettingsPersistenceStore,
        statusModel: BackgroundIndexingStatusModel? = nil,
        now: Date = Date()
    ) {
        self.settingsStore = settingsStore
        self.statusModel = statusModel
        self.now = now
        _settings = State(initialValue: settingsStore.backgroundIndexingSettings())
    }

    static let title = String(localized: "Search", bundle: .module)
    static let switchTitle = String(localized: "Make recent mail searchable", bundle: .module)
    static let windowTitle = String(localized: "How far back", bundle: .module)
    static let attachmentsTitle = String(localized: "Attachments too", bundle: .module)
    static let savingTitle = String(localized: "Save data and power", bundle: .module)

    private static let explanation = String(
        localized: "Downloads mail you haven’t opened yet in the background, except Trash and Spam.", bundle: .module
    )
    private static let attachmentsNote = String(localized: "PDF and text files up to 10 MB.", bundle: .module)
    private static let savingNote = String(
        localized: "Waits on mobile networks, in Low Data Mode and in Low Power Mode.", bundle: .module
    )

    var body: some View {
        SettingsGroup(title: Self.title, subtitle: settingsPhoneNote(
            settings.isEnabled ? Self.explanation + " " + Self.savingNote : Self.explanation
        )) {
            SettingsToggleRow(title: Self.switchTitle, subtitle: Self.explanation, isOn: binding(\.isEnabled))
                .onReceive(NotificationCenter.default.publisher(for: .brevBackgroundIndexingSettingsDidChange)) { _ in
                    settings = settingsStore.backgroundIndexingSettings()
                }
            if settings.isEnabled {
                SettingsPickerRow(title: Self.windowTitle, selection: binding(\.windowDays)) {
                    ForEach(BackgroundIndexingWindow.allCases) { Text(verbatim: $0.displayName).tag($0) }
                }
                SettingsToggleRow(
                    title: Self.attachmentsTitle, subtitle: Self.attachmentsNote, isOn: binding(\.indexAttachments)
                )
                SettingsToggleRow(
                    title: Self.savingTitle, subtitle: Self.savingNote, isOn: binding(\.requireUnmeteredNetworkAndPower)
                )
                if let statusModel { statusRow(statusModel) }
            }
        }
    }

    private func statusRow(_ model: BackgroundIndexingStatusModel) -> some View {
        let state = model.status.state
        let isProblem = BackgroundIndexingStatusPresentation.isProblem(state)
        return HStack(alignment: .firstTextBaseline, spacing: SettingsLayout.symbolSpacing) {
            SettingsSymbol(
                symbolName: BackgroundIndexingStatusPresentation.symbolName(status: model.status),
                color: isProblem ? theme.warning : theme.textSecondary
            )
            Text(verbatim: BackgroundIndexingStatusPresentation.summary(status: model.status, now: now))
                .settingsListDetail()
                .foregroundStyle((isProblem ? theme.warning : theme.textSecondary).color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if state == .paused(.userPaused) {
                SettingsButton(String(localized: "Resume", bundle: .module)) { model.onResume?() }
            } else {
                BrevOverflowMenu(label: String(localized: "Actions for \(Self.switchTitle)", bundle: .module)) {
                    if case .running = state {
                        Button(String(localized: "Pause", bundle: .module), systemImage: "pause") { model.onPause?() }
                    } else {
                        Button(String(localized: "Check Now", bundle: .module), systemImage: "arrow.clockwise") {
                            Task { await model.onIndexNow?() }
                        }
                    }
                    Button(String(localized: "Start Over", bundle: .module), systemImage: "arrow.counterclockwise") {
                        Task { await model.onResetIndexState?() }
                    }
                }
            }
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<BackgroundIndexingSettings, Value>) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { value in
                settings[keyPath: keyPath] = value
                settingsStore.save(settings)
                if settingsStore.defaults !== UserDefaults.standard {
                    NotificationCenter.default.post(name: .brevBackgroundIndexingSettingsDidChange, object: nil)
                }
            }
        )
    }
}
