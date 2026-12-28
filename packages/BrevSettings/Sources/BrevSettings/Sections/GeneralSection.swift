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
#if os(macOS)
import ServiceManagement
#endif

/// How Brev behaves on this device as a whole: login, links, shortcuts, iCloud and updates.
struct GeneralSection: View {
    @StoredSettings private var notifications: NotificationSettings
    @StoredSettings private var browser: BrowserSettings
    @StoredSettings private var preferenceSync: PreferenceSyncSettings
    @StoredSettings private var updates: UpdateSettings
    #if os(macOS)
    @AppStorage(MailKeyboardPreferences.singleKeyShortcuts) private var singleKeyShortcuts = true
    @State private var loginItem = LaunchAtLoginController()
    @State private var loginItemStatus: SMAppService.Status = .notRegistered
    @State private var checksMailByHand = false
    #endif

    private let settingsStore: SettingsPersistenceStore
    private let updateActions: SettingsUpdateActions

    init(settingsStore: SettingsPersistenceStore = .standard, updateActions: SettingsUpdateActions = .unavailable) {
        self.settingsStore = settingsStore
        self.updateActions = updateActions
        _notifications = StoredSettings(settingsStore)
        _browser = StoredSettings(settingsStore)
        _preferenceSync = StoredSettings(settingsStore)
        _updates = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(title: SettingsPage.general.title) {
            SettingsGroupStack {
                everydayGroup
                brevGroup
            }
        }
        #if os(macOS)
        .task {
            loginItemStatus = loginItem.status
            checksMailByHand = settingsStore.fetchScheduleSettings().interval == .manual
        }
        #endif
    }

    // MARK: - Everyday use

    private var everydayGroup: some View {
        SettingsGroup {
            #if os(macOS)
            loginRows
            SettingsToggleRow(
                title: String(localized: "Check mail when the window is closed", bundle: .module),
                subtitle: backgroundMailNote,
                isOn: $notifications.backgroundMailEnabled.onSet { _ in
                    // The app starts or stops the menu bar item.
                    NotificationCenter.default.post(name: .brevNotificationSettingsDidChange, object: nil)
                }
            )
            #endif
            SettingsPickerRow(
                title: String(localized: "Open links in", bundle: .module), selection: $browser.preferredBrowser
            ) {
                ForEach(BrowserChoice.availableChoices) { Text($0.title).tag($0) }
            }
            #if os(macOS)
            SettingsToggleRow(
                title: String(localized: "Single-key shortcuts", bundle: .module),
                subtitle: String(
                    localized: "Use single-key shortcuts in the message list and reader. Shortcuts pause while you type.",
                    bundle: .module
                ),
                isOn: $singleKeyShortcuts
            )
            #endif
            ClockFormatSettingsRow(settingsStore: settingsStore)
        }
    }

    #if os(macOS)
    /// Only the released apps may start with the Mac, never a test build.
    @ViewBuilder
    private var loginRows: some View {
        if LaunchAtLoginAvailability.isAvailable(bundleIdentifier: Bundle.main.bundleIdentifier) {
            SettingsToggleRow(
                title: String(localized: "Open Brev at login", bundle: .module),
                subtitle: loginItemStatus == .requiresApproval
                    ? String(localized: "macOS needs your approval in System Settings first.", bundle: .module) : "",
                isOn: Binding(
                    get: { loginItemStatus == .enabled },
                    set: { isOn in
                        try? loginItem.setEnabled(isOn)
                        $notifications.update { $0.launchAtLoginRequested = isOn }
                        loginItemStatus = loginItem.status
                    }
                ),
                isEnabled: loginItemStatus != .requiresApproval
            )
            if loginItemStatus == .requiresApproval {
                SettingsButton(String(localized: "Open Login Items Settings…", bundle: .module)) {
                    loginItem.openSystemSettings()
                }
            }
        }
    }

    private var backgroundMailNote: String {
        notifications.backgroundMailEnabled && checksMailByHand
            ? String(
                localized: "Your fetch schedule is set to Manually, so background checking only listens for server pushes.",
                bundle: .module
            )
            : String(localized: "Brev stays in the menu bar.", bundle: .module)
    }
    #endif

    // MARK: - Brev itself

    private var brevGroup: some View {
        SettingsGroup(subtitle: settingsPhoneNote(String(
            localized: "Settings sync through your own iCloud: signatures, templates, VIP senders, smart views and more. Never mail, accounts or passwords.",
            bundle: .module
        ))) {
            SettingsToggleRow(
                title: String(localized: "Same settings on all devices", bundle: .module),
                subtitle: String(
                    localized: "Through your own iCloud: signatures, templates, VIP senders, smart views and more. Never mail, accounts or passwords.",
                    bundle: .module
                ),
                isOn: $preferenceSync.isICloudSyncEnabled
            )
            if updateActions.isManualCheckAvailable {
                SettingsPickerRow(
                    title: String(localized: "Look for updates", bundle: .module),
                    subtitle: String(localized: "Update checks contact henrikogaard.github.io.", bundle: .module),
                    selection: $updates.cadence.onSet { _ in updateActions.settingsDidChange(updates) }
                ) {
                    ForEach(UpdateCheckCadence.allCases) { Text($0.title).tag($0) }
                }
            }
            SettingsNavigationRow(SettingsSubpage.about.title, value: AboutSectionPresentation.shortVersion, to: .about)
        }
    }
}

/// Picks 12 or 24 hours, for every time Brev shows.
struct ClockFormatSettingsRow: View {
    @AppStorage private var clockFormat: CalendarClockFormat

    /// The Mac's menu shows the choice itself.
    private static func selectionTitle(_ format: CalendarClockFormat) -> String? {
        #if os(macOS)
        nil
        #else
        format.title
        #endif
    }

    init(settingsStore: SettingsPersistenceStore = .standard) {
        _clockFormat = AppStorage(
            wrappedValue: .system, CalendarClockFormat.key, store: settingsStore.defaults
        )
    }

    var body: some View {
        SettingsPickerRow(
            title: CalendarClockFormat.settingTitle,
            subtitle: String(localized: "System follows your device’s clock.", bundle: .module),
            selection: $clockFormat,
            selectionTitle: Self.selectionTitle(clockFormat)
        ) {
            ForEach(CalendarClockFormat.allCases, id: \.self) { format in
                Text(format.title).tag(format)
            }
        }
    }
}
