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
    @BrevPreference(MailKeyboardPreferences.singleKeyShortcuts) private var singleKeyShortcuts = true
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

    // Shared with settings search, which scrolls to a row by its title.
    static let loginTitle = String(localized: "Open Brev at login", bundle: .module)
    static let backgroundTitle = String(localized: "Check mail when the window is closed", bundle: .module)
    static let browserTitle = String(localized: "Open links in", bundle: .module)
    static let keysTitle = String(localized: "Single-key shortcuts", bundle: .module)
    static let syncTitle = String(localized: "Same settings on all devices", bundle: .module)
    static let updatesTitle = String(localized: "Look for updates", bundle: .module)

    // MARK: - Everyday use

    private var everydayGroup: some View {
        SettingsGroup {
            #if os(macOS)
            loginRows
            backgroundRows
            #endif
            SettingsPickerRow(title: Self.browserTitle, selection: $browser.preferredBrowser) {
                ForEach(BrowserChoice.availableChoices) { Text($0.title).tag($0) }
            }
            #if os(macOS)
            SettingsToggleRow(
                title: Self.keysTitle,
                subtitle: String(
                    localized: "Press R to reply or E to archive, for example. The Help menu lists them all.",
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
                title: Self.loginTitle,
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
                BrevInlineStatus(
                    message: String(localized: "macOS needs your approval first.", bundle: .module),
                    tone: .warning,
                    actionTitle: SystemSettingsPage.openTitle,
                    onAction: { loginItem.openSystemSettings() }
                )
                .settingsStatusPlacement()
            }
        }
    }

    /// ADR-0075: explicit opt-in for keeping the fetch loop and menu-bar status
    /// alive with no window open.
    @ViewBuilder
    private var backgroundRows: some View {
        SettingsToggleRow(
            title: Self.backgroundTitle,
            subtitle: String(localized: "Brev stays in the menu bar and keeps alerting you.", bundle: .module),
            isOn: $notifications.backgroundMailEnabled.onSet { _ in
                // The app starts or stops the menu bar item.
                NotificationCenter.default.post(name: .brevNotificationSettingsDidChange, object: nil)
            }
        )
        if notifications.backgroundMailEnabled, checksMailByHand {
            BrevInlineStatus(
                message: String(
                    localized: "Brev is set to check for mail manually, so you only hear from servers that announce new mail themselves.",
                    bundle: .module
                ),
                tone: .info,
                lineLimit: nil
            )
            .settingsStatusPlacement()
        }
    }
    #endif

    // MARK: - Brev itself

    private static let syncNote = String(
        localized: "Through your own iCloud: signatures, templates, VIP senders, Smart Views and more. Never mail, accounts or passwords.",
        bundle: .module
    )

    private var brevGroup: some View {
        SettingsGroup(subtitle: settingsPhoneNote(Self.syncNote)) {
            SettingsToggleRow(
                title: Self.syncTitle, subtitle: Self.syncNote, isOn: $preferenceSync.isICloudSyncEnabled
            )
            if updateActions.isManualCheckAvailable {
                SettingsPickerRow(
                    title: Self.updatesTitle,
                    subtitle: String(localized: "Brev asks henrikogaard.github.io for new versions.", bundle: .module),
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
    @BrevPreference private var clockFormat: CalendarClockFormat

    /// The Mac's menu shows the choice itself.
    private static func selectionTitle(_ format: CalendarClockFormat) -> String? {
        #if os(macOS)
        nil
        #else
        format.title
        #endif
    }

    init(settingsStore: SettingsPersistenceStore = .standard) {
        _clockFormat = BrevPreference(
            wrappedValue: .system, CalendarClockFormat.key, store: settingsStore.defaults
        )
    }

    var body: some View {
        SettingsPickerRow(
            title: CalendarClockFormat.settingTitle,
            selection: $clockFormat,
            selectionTitle: Self.selectionTitle(clockFormat)
        ) {
            ForEach(CalendarClockFormat.allCases, id: \.self) { format in
                Text(format.title).tag(format)
            }
        }
    }
}
