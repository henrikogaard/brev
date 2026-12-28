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
import BrevThemes
import SwiftUI
import UserNotifications
#if os(macOS)
import ServiceManagement
#endif

/// When Brev alerts about new mail, how it sounds, and what it counts.
struct NotificationSection: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @State private var settings: NotificationSettings
    /// Unknown until it has been read, so the page never opens on a warning it takes back.
    @State private var authorizationStatus: BrevSettingsNotificationAuthStatus?
    @State private var isRequestingAuthorization = false
    @State private var testResult: TestResult?
    #if os(macOS)
    @State private var launchAtLoginController = LaunchAtLoginController()
    @State private var launchAtLoginStatus: SMAppService.Status = .notRegistered
    #endif

    private let settingsStore: SettingsPersistenceStore
    private let accounts: [BrevAccount]
    /// Whether an account's backend can make a trusted sign-in assessment
    /// (ADR-0088); false hides the consent switches.
    private let signInAssessmentAvailable: (BrevAccount.ID) -> Bool
    /// Whether an account has an Archive destination, which gates the Archive
    /// post-use action for sign-in codes.
    private let signInArchiveAvailable: (BrevAccount.ID) async -> Bool?
    /// Called when per-account sign-in consent changes so the session cancels
    /// pending work and dismisses any visible panel (ADR-0088 §5).
    private let onSignInCodeConsentChanged: (BrevAccount.ID) -> Void
    private let authorizationStatusProvider: () async -> BrevSettingsNotificationAuthStatus

    /// - Parameter authorizationStatus: Reads the system permission; tests inject a fixed status
    ///   because the notification center is unavailable in a test host.
    init(
        settingsStore: SettingsPersistenceStore = .standard,
        accounts: [BrevAccount] = [],
        signInAssessmentAvailable: @escaping (BrevAccount.ID) -> Bool = { _ in false },
        signInArchiveAvailable: @escaping (BrevAccount.ID) async -> Bool? = { _ in false },
        onSignInCodeConsentChanged: @escaping (BrevAccount.ID) -> Void = { _ in },
        authorizationStatus: @escaping () async -> BrevSettingsNotificationAuthStatus = {
            let systemSettings = await UNUserNotificationCenter.current().notificationSettings()
            return BrevSettingsNotificationAuthStatus.map(systemSettings.authorizationStatus)
        }
    ) {
        self.settingsStore = settingsStore
        self.accounts = accounts
        self.signInAssessmentAvailable = signInAssessmentAvailable
        self.signInArchiveAvailable = signInArchiveAvailable
        self.onSignInCodeConsentChanged = onSignInCodeConsentChanged
        authorizationStatusProvider = authorizationStatus
        _settings = State(initialValue: settingsStore.notificationSettings())
    }

    // Shared with settings search, which scrolls to a row by its title.
    static let title = String(localized: "Notifications", bundle: .module)
    static let alertsTitle = String(localized: "Notifications for new mail", bundle: .module)
    static let panelTitle = String(localized: "Panel at the top of the screen", bundle: .module)
    static let filterTitle = String(localized: "Alert for", bundle: .module)
    static let soundTitle = String(localized: "Sound", bundle: .module)
    static let previewTitle = String(localized: "Show sender and subject", bundle: .module)
    static let accountsTitle = String(localized: "Accounts", bundle: .module)
    static let quietHoursTitle = String(localized: "Quiet hours", bundle: .module)
    static let backgroundTitle = String(localized: "Check for mail when no window is open", bundle: .module)
    static let loginTitle = String(localized: "Open Brev when you log in", bundle: .module)
    static let countTitle = settingsText(
        mac: String(localized: "Unread count on the Dock icon", bundle: .module),
        phone: String(localized: "Unread count on the app icon", bundle: .module)
    )

    private enum TestResult {
        case sent
        case failed(String)
    }

    var body: some View {
        SectionScaffold(title: Self.title) {
            SettingsGroupStack {
                alertGroup
                countGroup
                accountGroup
                if hasAlerts { quietHoursGroup }
                #if os(macOS)
                backgroundGroup
                #endif
                if !accounts.isEmpty {
                    SignInCodeSettingsGroup(
                        accounts: accounts,
                        settingsStore: settingsStore,
                        isAvailable: signInAssessmentAvailable,
                        isArchiveAvailable: signInArchiveAvailable,
                        onChange: onSignInCodeConsentChanged
                    )
                }
            }
        }
        .task { await refreshAuthorizationStatus() }
        .onReturnToApp { Task { await refreshAuthorizationStatus() } }
        #if os(macOS)
            .task { launchAtLoginStatus = launchAtLoginController.status }
        #endif
    }

    /// The panel works without system notifications, so either one makes the
    /// choices about alerts matter.
    private var hasAlerts: Bool {
        #if os(macOS)
        settings.notificationsEnabled || settings.newMailPanelEnabled
        #else
        settings.notificationsEnabled
        #endif
    }

    // MARK: Alerts

    private var alertGroup: some View {
        SettingsGroup(
            title: "",
            subtitle: settingsText(
                mac: "",
                phone: String(
                    localized: "iOS decides how often Brev checks for mail in the background, so alerts can arrive late when Brev is closed.",
                    bundle: .module
                )
            ),
            symbolName: "bell"
        ) {
            SettingsRowStack {
                SettingsToggleRow(
                    symbolName: "bell.badge", title: Self.alertsTitle, subtitle: "", isOn: notificationsEnabledBinding
                )
                if settings.notificationsEnabled { permission }
                #if os(macOS)
                SettingsToggleRow(
                    symbolName: "rectangle.topthird.inset.filled",
                    title: Self.panelTitle,
                    subtitle: String(
                        localized: "Shows new mail with buttons to archive, mark as read and reply.", bundle: .module
                    ),
                    isOn: binding(for: \.newMailPanelEnabled, announces: true)
                )
                #endif
                if hasAlerts {
                    SettingsPickerRow(
                        symbolName: "line.3.horizontal.decrease.circle",
                        title: Self.filterTitle,
                        subtitle: settings.alertFilter.subtitle,
                        selection: binding(for: \.alertFilter)
                    ) {
                        ForEach(NotificationAlertFilter.allCases) { Text(verbatim: $0.title).tag($0) }
                    }
                }
                if settings.notificationsEnabled { soundRow }
                // Widgets follow it too, so it stays without any alerts.
                SettingsToggleRow(
                    symbolName: "text.bubble",
                    title: Self.previewTitle,
                    subtitle: String(localized: "In notifications and widgets.", bundle: .module),
                    isOn: binding(for: \.showPreviews, announces: true),
                    alwaysExplains: true
                )
                if settings.notificationsEnabled, canSendTest { test }
            }
        }
    }

    /// Off is one of the sounds, as in System Settings.
    private var soundRow: some View {
        SettingsPickerRow(
            symbolName: "speaker.wave.2",
            title: Self.soundTitle,
            subtitle: "",
            selection: Binding(
                get: { settings.soundEnabled ? settings.newMailSound : NewMailSound?.none },
                set: { choice in
                    settings.soundEnabled = choice != nil
                    if let choice { settings.newMailSound = choice }
                    settingsStore.save(settings)
                }
            )
        ) {
            Text("None", bundle: .module).tag(NewMailSound?.none)
            Divider()
            ForEach(NewMailSound.allCases, id: \.self) { Text(verbatim: $0.title).tag(Optional($0)) }
        }
    }

    /// Permission only matters while something is missing.
    @ViewBuilder
    private var permission: some View {
        if let authorizationStatus,
           let message = NotificationPanePresentation.permissionMessage(for: authorizationStatus) {
            let asks = authorizationStatus == .notDetermined
            BrevInlineStatus(
                message: message,
                tone: authorizationStatus == .denied ? .warning : .info,
                actionTitle: asks ? String(localized: "Allow…", bundle: .module) : SystemSettingsPage.openTitle,
                onAction: {
                    if asks {
                        Task { await requestAuthorization() }
                    } else {
                        SystemSettingsPage.notifications.open()
                    }
                },
                lineLimit: nil
            )
            .settingsStatusPlacement()
            .disabled(isRequestingAuthorization)
        }
    }

    @ViewBuilder
    private var test: some View {
        SettingsButtonRow {
            SettingsButton(String(localized: "Send a Test", bundle: .module)) {
                Task { await sendTest() }
            }
        }
        .settingsStackedControl()
        switch testResult {
        case .sent:
            BrevInlineStatus(
                message: String(localized: "The test is sent. It appears in a moment.", bundle: .module), tone: .success
            )
            .settingsStatusPlacement()
        case .failed(let reason):
            BrevInlineStatus(
                message: String(localized: "Couldn’t send the test. \(reason)", bundle: .module),
                tone: .danger,
                lineLimit: nil
            )
            .settingsStatusPlacement()
        case nil:
            EmptyView()
        }
    }

    // MARK: Unread count

    private var countGroup: some View {
        SettingsGroup(title: "", subtitle: settingsText(mac: "", phone: countNote), symbolName: "app.badge") {
            SettingsPickerRow(
                symbolName: "app.badge",
                title: Self.countTitle,
                subtitle: countNote,
                selection: Binding(
                    get: { count },
                    set: { choice in
                        settings.badgeEnabled = choice != .off
                        if choice != .off { settings.badgePolicy = choice }
                        settingsStore.save(settings)
                    }
                )
            ) {
                Text(verbatim: NotificationBadgePolicy.off.title).tag(NotificationBadgePolicy.off)
                Divider()
                ForEach(countChoices, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
        }
    }

    private var count: NotificationBadgePolicy {
        settings.badgeEnabled ? settings.badgePolicy : .off
    }

    /// There is nothing to choose between with a single account.
    private var countChoices: [NotificationBadgePolicy] {
        accounts.count > 1 || count == .selectedSources
            ? [.inboxUnread, .selectedSources, .allUnread]
            : [.inboxUnread, .allUnread]
    }

    private var countNote: String {
        count == .selectedSources
            ? String(localized: "Counts the Inbox of the accounts you choose below.", bundle: .module)
            : ""
    }

    // MARK: Accounts

    /// Only the choices that change something right now.
    private var accountOptions: [SettingsAccountOption] {
        var options: [SettingsAccountOption] = []
        if hasAlerts {
            options.append(SettingsAccountOption(title: String(localized: "Alerts", bundle: .module)) {
                accountBinding($0, \.notificationsEnabled)
            })
        }
        if settings.notificationsEnabled, settings.soundEnabled {
            options.append(SettingsAccountOption(title: Self.soundTitle) { accountBinding($0, \.soundEnabled) })
        }
        if count == .selectedSources {
            options.append(SettingsAccountOption(title: String(localized: "Unread count", bundle: .module)) {
                accountBinding($0, \.badgeEnabled)
            })
        }
        return options
    }

    /// One account needs no list of its own, unless something is off for it.
    private func isWorthShowing(_ options: [SettingsAccountOption]) -> Bool {
        guard accounts.count <= 1 else { return !options.isEmpty }
        return accounts.contains { account in options.contains { !$0.isOn(account.id).wrappedValue } }
    }

    @ViewBuilder
    private var accountGroup: some View {
        let options = accountOptions
        if isWorthShowing(options) {
            SettingsGroup(title: Self.accountsTitle, subtitle: "", symbolName: "person.2") {
                SettingsAccountOptions(accounts: accounts, options: options)
            }
        }
    }

    // MARK: Quiet hours

    private var quietHoursGroup: some View {
        SettingsGroup(
            title: "", subtitle: settingsText(mac: "", phone: Self.quietHoursNote), symbolName: "moon.zzz"
        ) {
            SettingsRowStack {
                SettingsToggleRow(
                    symbolName: "moon.zzz",
                    title: Self.quietHoursTitle,
                    subtitle: Self.quietHoursNote,
                    isOn: binding(for: \.quietHoursEnabled)
                )
                if settings.quietHoursEnabled {
                    quietTimes
                    if settings.quietHoursStart == settings.quietHoursEnd {
                        BrevInlineStatus(
                            message: String(localized: "It’s quiet all day.", bundle: .module), tone: .info
                        )
                        .settingsStatusPlacement()
                    }
                }
            }
        }
    }

    private static let quietHoursNote = String(
        localized: "No alerts or sounds for new mail. The mail still arrives.", bundle: .module
    )

    @ViewBuilder
    private var quietTimes: some View {
        #if os(macOS)
        HStack(spacing: BrevSpacing.sm) {
            SettingsRowLabel(
                symbolName: "clock", title: String(localized: "Between", bundle: .module), subtitle: ""
            )
            .accessibilityHidden(true)
            Spacer(minLength: BrevSpacing.sm)
            hourPicker(String(localized: "Quiet from", bundle: .module), \.quietHoursStart)
                .labelsHidden()
                .fixedSize()
            Text("and", bundle: .module)
                .brevFont(.body, desktopSize: 13)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityHidden(true)
            hourPicker(String(localized: "Quiet until", bundle: .module), \.quietHoursEnd)
                .labelsHidden()
                .fixedSize()
        }
        #else
        hourPicker(String(localized: "From", bundle: .module), \.quietHoursStart)
        hourPicker(String(localized: "Until", bundle: .module), \.quietHoursEnd)
        #endif
    }

    private func hourPicker(_ title: String, _ hour: WritableKeyPath<NotificationSettings, Int>) -> some View {
        let locale = settingsStore.clockLocale(for: locale)
        return Picker(selection: binding(for: hour)) {
            ForEach(0 ..< 24, id: \.self) {
                Text(verbatim: NotificationSettings.hourLabel($0, locale: locale)).tag($0)
            }
        } label: {
            Text(verbatim: title).foregroundStyle(theme.textPrimary.color)
        }
        #if os(iOS)
        .pickerStyle(.menu)
        .tint(theme.textSecondary.color)
        #endif
    }

    // MARK: In the background

    #if os(macOS)
    /// ADR-0075: explicit opt-in for keeping the fetch loop and menu-bar
    /// status alive with no window open, plus opening Brev at login.
    private var backgroundGroup: some View {
        SettingsGroup(title: "", subtitle: "", symbolName: "menubar.arrow.up.rectangle") {
            SettingsRowStack {
                SettingsToggleRow(
                    symbolName: "menubar.arrow.up.rectangle",
                    title: Self.backgroundTitle,
                    subtitle: String(
                        localized: "Brev stays in the menu bar and keeps alerting you. Otherwise alerts stop when you close its window.",
                        bundle: .module
                    ),
                    isOn: binding(for: \.backgroundMailEnabled, announces: true)
                )
                if settings.backgroundMailEnabled {
                    if settingsStore.fetchScheduleSettings().interval == .manual {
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
                    if LaunchAtLoginAvailability.isAvailable(bundleIdentifier: Bundle.main.bundleIdentifier) {
                        openAtLogin
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var openAtLogin: some View {
        SettingsToggleRow(
            symbolName: "power",
            title: Self.loginTitle,
            subtitle: "",
            isOn: Binding(
                get: { launchAtLoginStatus == .enabled },
                set: { newValue in
                    try? launchAtLoginController.setEnabled(newValue)
                    settings.launchAtLoginRequested = newValue
                    settingsStore.save(settings)
                    launchAtLoginStatus = launchAtLoginController.status
                }
            ),
            isEnabled: launchAtLoginStatus != .requiresApproval
        )
        if launchAtLoginStatus == .requiresApproval {
            BrevInlineStatus(
                message: String(localized: "macOS needs your approval first.", bundle: .module),
                tone: .warning,
                actionTitle: SystemSettingsPage.openTitle,
                onAction: { launchAtLoginController.openSystemSettings() }
            )
            .settingsStatusPlacement()
        }
    }
    #endif

    // MARK: Permission and test

    private var canSendTest: Bool {
        authorizationStatus.map { $0 != .notDetermined && $0 != .denied } ?? false
    }

    private func requestAuthorization() async {
        guard !isRequestingAuthorization else { return }
        isRequestingAuthorization = true
        defer { isRequestingAuthorization = false }
        let options: UNAuthorizationOptions = [.alert, .badge, .sound, .providesAppNotificationSettings]
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: options)
        } catch {
            // Permission is user-owned; status below reflects the result.
        }
        await refreshAuthorizationStatus()
    }

    private func refreshAuthorizationStatus() async {
        authorizationStatus = await authorizationStatusProvider()
    }

    private func sendTest() async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Brev test notification", bundle: .module)
        content.body = String(localized: "If you can read this, notifications are working.", bundle: .module)
        content.sound = settings.newMailSound.notificationSound(enabled: settings.soundEnabled)
        let request = UNNotificationRequest(
            identifier: "brev.test.\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
            testResult = .sent
        } catch {
            testResult = .failed(error.localizedDescription)
        }
    }

    // MARK: Bindings

    private func accountBinding(
        _ accountID: BrevAccount.ID,
        _ keyPath: WritableKeyPath<NotificationSettings.AccountOverride, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { settings.accountOverride(for: accountID)[keyPath: keyPath] },
            set: { newValue in
                var override = settings.accountOverride(for: accountID)
                override[keyPath: keyPath] = newValue
                settings.setAccountOverride(
                    accountID: accountID,
                    notificationsEnabled: override.notificationsEnabled,
                    badgeEnabled: override.badgeEnabled,
                    soundEnabled: override.soundEnabled
                )
                settingsStore.save(settings)
            }
        )
    }

    /// - Parameter announces: Tells the rest of the app at once: the panel and
    ///   the background check start or stop (#307, ADR-0075), and the widgets
    ///   drop stored previews without waiting for the next count (ADR-0083).
    private func binding<Value>(
        for keyPath: WritableKeyPath<NotificationSettings, Value>, announces: Bool = false
    ) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { newValue in
                settings[keyPath: keyPath] = newValue
                settingsStore.save(settings)
                if announces { NotificationCenter.default.post(name: .brevNotificationSettingsDidChange, object: nil) }
            }
        )
    }

    private var notificationsEnabledBinding: Binding<Bool> {
        Binding(
            get: { settings.notificationsEnabled },
            set: { newValue in
                settings.notificationsEnabled = newValue
                settingsStore.save(settings)
                NotificationCenter.default.post(name: .brevNotificationSettingsDidChange, object: nil)
                guard newValue else { return }
                Task {
                    await requestAuthorization()
                    NotificationCenter.default.post(name: .brevNotificationSettingsDidChange, object: nil)
                }
            }
        )
    }
}

/// Mirrors the subset of `UNAuthorizationStatus` the settings UI surfaces.
/// Kept local to `BrevSettings` so the package doesn't import the
/// `BrevMail` notification surface (which would create a circular
/// dependency — `BrevMail` already depends on `BrevSettings`).
public enum BrevSettingsNotificationAuthStatus: String, Sendable, CaseIterable {
    case notDetermined
    case denied
    case authorized
    case provisional
    case ephemeral

    static func map(_ status: UNAuthorizationStatus) -> BrevSettingsNotificationAuthStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .authorized: return .authorized
        case .provisional: return .provisional
        #if os(iOS)
        case .ephemeral: return .ephemeral
        #endif
        @unknown default: return .notDetermined
        }
    }
}
