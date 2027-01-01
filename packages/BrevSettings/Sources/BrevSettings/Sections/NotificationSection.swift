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

/// Which new mail interrupts, how, and when Brev stays quiet.
struct NotificationSection: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @StoredSettings private var settings: NotificationSettings
    @State private var signInCodes: SignInCodeSettings
    /// Unknown until it has been read, so the page never opens on a warning it takes back.
    @State private var authorizationStatus: BrevSettingsNotificationAuthStatus?
    @State private var backgroundMail = BackgroundMailStatus.available
    @State private var isRequestingAuthorization = false
    @State private var testResult: TestResult?

    private let settingsStore: SettingsPersistenceStore
    private let accounts: [BrevAccount]
    private let authorizationStatusProvider: () async -> BrevSettingsNotificationAuthStatus
    private let backgroundMailProvider: @MainActor () -> BackgroundMailStatus

    /// - Parameters:
    ///   - authorizationStatus: Reads the system permission; tests inject a fixed status
    ///     because the notification center is unavailable in a test host.
    ///   - backgroundMail: Reads whether Brev may check for mail while it is closed.
    init(
        settingsStore: SettingsPersistenceStore = .standard,
        accounts: [BrevAccount] = [],
        authorizationStatus: @escaping () async -> BrevSettingsNotificationAuthStatus = {
            let systemSettings = await UNUserNotificationCenter.current().notificationSettings()
            return BrevSettingsNotificationAuthStatus.map(systemSettings.authorizationStatus)
        },
        backgroundMail: @escaping @MainActor () -> BackgroundMailStatus = { .current }
    ) {
        self.settingsStore = settingsStore
        self.accounts = accounts
        authorizationStatusProvider = authorizationStatus
        backgroundMailProvider = backgroundMail
        _settings = StoredSettings(settingsStore)
        _signInCodes = State(initialValue: SignInCodeSettings.load(from: settingsStore.defaults))
    }

    // Shared with settings search, which scrolls to a row by its title.
    static let alertsTitle = String(localized: "Notifications for new mail", bundle: .module)
    static let panelTitle = String(localized: "Panel at the top of the screen", bundle: .module)
    static let filterTitle = String(localized: "Alert for", bundle: .module)
    static let soundTitle = String(localized: "Sound", bundle: .module)
    static let previewTitle = String(localized: "Show sender and subject", bundle: .module)
    static let quietHoursTitle = String(localized: "Quiet hours", bundle: .module)
    static let countTitle = settingsText(
        mac: String(localized: "Unread count on the Dock icon", bundle: .module),
        phone: String(localized: "Unread count on the app icon", bundle: .module)
    )

    private enum TestResult {
        case sent
        case failed(String)
    }

    var body: some View {
        SectionScaffold(title: SettingsPage.notifications.title) {
            SettingsGroupStack {
                alertGroup
                countGroup
                if settings.hasAlerts { quietHoursGroup }
                moreGroup
            }
        }
        .task { await refreshAuthorizationStatus() }
        .onReturnToApp { Task { await refreshAuthorizationStatus() } }
        // The pages below this one change what these rows say.
        .onAppear {
            $settings.reload()
            signInCodes = SignInCodeSettings.load(from: settingsStore.defaults)
        }
    }

    // MARK: - New mail

    private var alertGroup: some View {
        SettingsListGroup(subtitle: settingsText(
            mac: settings.hasAlerts && !settings.backgroundMailEnabled
                ? String(
                    localized: "Alerts stop when you close the Brev window. You can let Brev check mail without it in General.",
                    bundle: .module
                )
                : "",
            phone: String(
                localized: "iOS decides how often Brev checks for mail in the background, so alerts can arrive late when Brev is closed.",
                bundle: .module
            )
        )) {
            SettingsToggleRow(
                title: Self.alertsTitle,
                isOn: $settings.notificationsEnabled.onSet { isOn in
                    postChange()
                    guard isOn else { return }
                    Task {
                        await requestAuthorization()
                        postChange()
                    }
                }
            )
            if settings.notificationsEnabled {
                permission
                if canAlert { backgroundStatus }
            }
            #if os(macOS)
            SettingsToggleRow(
                title: Self.panelTitle,
                subtitle: String(
                    localized: "Shows new mail with buttons to archive, mark as read and reply.", bundle: .module
                ),
                isOn: $settings.newMailPanelEnabled.onSet { _ in postChange() }
            )
            #endif
            if settings.hasAlerts {
                SettingsPickerRow(
                    title: Self.filterTitle,
                    subtitle: settings.alertFilter.subtitle,
                    selection: $settings.alertFilter
                ) {
                    ForEach(NotificationAlertFilter.allCases) { Text(verbatim: $0.title).tag($0) }
                }
            }
            if settings.notificationsEnabled { soundRow }
            // Widgets follow it too, so it stays without any alerts.
            SettingsToggleRow(
                title: Self.previewTitle,
                subtitle: String(localized: "In notifications and widgets.", bundle: .module),
                // The widget drops its stored previews at once (ADR-0083).
                isOn: $settings.showPreviews.onSet { _ in postChange() }
            )
            if canSendTest { testStatus }
        } actions: {
            if canSendTest {
                SettingsButton(String(localized: "Send a Test", bundle: .module)) {
                    Task { await sendTest() }
                }
            }
        }
    }

    /// Off is one of the sounds, as in System Settings.
    private var soundRow: some View {
        SettingsPickerRow(
            title: Self.soundTitle,
            selection: Binding(
                get: { settings.soundEnabled ? settings.newMailSound : NewMailSound?.none },
                set: { choice in
                    $settings.update {
                        $0.soundEnabled = choice != nil
                        if let choice { $0.newMailSound = choice }
                    }
                }
            )
        ) {
            Text("None", bundle: .module).tag(NewMailSound?.none)
            Divider()
            ForEach(NewMailSound.allCases, id: \.self) { Text(verbatim: $0.title).tag(Optional($0)) }
        }
    }

    /// Tells the rest of the app at once: the panel starts or stops (#307), and
    /// the widgets drop stored previews.
    private func postChange() {
        NotificationCenter.default.post(name: .brevNotificationSettingsDidChange, object: nil)
    }

    // MARK: - Unread count

    private var countGroup: some View {
        SettingsGroup(subtitle: settingsPhoneNote(countNote)) {
            SettingsPickerRow(
                title: Self.countTitle,
                subtitle: countNote,
                selection: Binding(
                    get: { count },
                    set: { choice in
                        $settings.update {
                            $0.badgeEnabled = choice != .off
                            if choice != .off { $0.badgePolicy = choice }
                        }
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

    // MARK: - Quiet hours

    private static let quietHoursNote = String(
        localized: "No alerts or sounds for new mail. The mail still arrives.", bundle: .module
    )

    private var quietHoursGroup: some View {
        SettingsGroup(subtitle: settingsPhoneNote(Self.quietHoursNote)) {
            SettingsToggleRow(
                title: Self.quietHoursTitle, subtitle: Self.quietHoursNote, isOn: $settings.quietHoursEnabled
            )
            if settings.quietHoursEnabled {
                quietTimes
                if settings.quietHoursStart == settings.quietHoursEnd {
                    BrevInlineStatus(message: String(localized: "It's quiet all day.", bundle: .module), tone: .info)
                        .settingsStatusPlacement()
                }
            }
        }
    }

    @ViewBuilder
    private var quietTimes: some View {
        #if os(macOS)
        HStack(spacing: BrevSpacing.sm) {
            SettingsRowLabel(title: String(localized: "Between", bundle: .module))
                .accessibilityHidden(true)
            Spacer(minLength: BrevSpacing.sm)
            hourPicker(String(localized: "Quiet from", bundle: .module), $settings.quietHoursStart)
                .labelsHidden()
                .fixedSize()
            Text("and", bundle: .module)
                .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityHidden(true)
            hourPicker(String(localized: "Quiet until", bundle: .module), $settings.quietHoursEnd)
                .labelsHidden()
                .fixedSize()
        }
        #else
        hourPicker(String(localized: "From", bundle: .module), $settings.quietHoursStart)
        hourPicker(String(localized: "Until", bundle: .module), $settings.quietHoursEnd)
        #endif
    }

    private func hourPicker(_ title: String, _ hour: Binding<Int>) -> some View {
        let locale = settingsStore.clockLocale(for: locale)
        return Picker(selection: hour) {
            ForEach(0 ..< 24, id: \.self) {
                Text(verbatim: NotificationSettings.hourLabel($0, locale: locale)).tag($0)
            }
        } label: {
            Text(verbatim: title).foregroundStyle(theme.textPrimary.color)
        }
        .brevMenuPicker()
    }

    // MARK: - The pages below

    private var moreGroup: some View {
        SettingsGroup {
            if !accounts.isEmpty {
                SettingsNavigationRow(
                    SettingsSubpage.notificationAccounts.title,
                    value: accountSummary,
                    to: .notificationAccounts
                )
            }
            SettingsNavigationRow(
                SettingsSubpage.signInCodes.title,
                value: settingsOnOff(accounts.contains { account in
                    let choice = signInCodes.accountOverride(for: account.id)
                    return choice.codesEnabled || choice.linksEnabled
                }),
                to: .signInCodes
            )
        }
    }

    /// How many accounts differ from the choices above.
    private var accountSummary: String {
        let countsChosenInboxes = count == .selectedSources
        let differing = accounts.count { account in
            let choice = settings.accountOverride(for: account.id)
            return !choice.notificationsEnabled || !choice.soundEnabled || (countsChosenInboxes && !choice.badgeEnabled)
        }
        return differing == 0 ? String(localized: "All the same", bundle: .module) : settingsCount(differing)
    }

    // MARK: - Permission and test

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

    /// Alerts are allowed, but iOS keeps Brev from finding new mail while it is closed.
    @ViewBuilder
    private var backgroundStatus: some View {
        if let message = NotificationPanePresentation.backgroundMessage(for: backgroundMail) {
            let canOpen = backgroundMail == .off
            BrevInlineStatus(
                message: message,
                tone: canOpen ? .warning : .info,
                actionTitle: canOpen ? SystemSettingsPage.openTitle : nil,
                onAction: canOpen ? { SystemSettingsPage.app.open() } : nil,
                lineLimit: nil
            )
            .settingsStatusPlacement()
        }
    }

    @ViewBuilder
    private var testStatus: some View {
        switch testResult {
        case .sent:
            BrevInlineStatus(
                message: String(localized: "The test is sent. It appears in a moment.", bundle: .module), tone: .success
            )
            .settingsStatusPlacement()
        case .failed(let reason):
            BrevInlineStatus(
                message: String(localized: "Couldn't send the test. \(reason)", bundle: .module),
                tone: .danger,
                lineLimit: nil
            )
            .settingsStatusPlacement()
        case nil:
            EmptyView()
        }
    }

    private var canSendTest: Bool { settings.notificationsEnabled && canAlert }

    private var canAlert: Bool {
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
        backgroundMail = backgroundMailProvider()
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
}

private extension NotificationSettings {
    /// The panel works without system notifications, so either one makes the
    /// choices about alerts matter.
    var hasAlerts: Bool {
        #if os(macOS)
        notificationsEnabled || newMailPanelEnabled
        #else
        notificationsEnabled
        #endif
    }
}

/// Which accounts may alert, make a sound and count on the app icon.
struct NotificationAccountsSection: View {
    @StoredSettings private var settings: NotificationSettings
    private let accounts: [BrevAccount]

    init(settingsStore: SettingsPersistenceStore = .standard, accounts: [BrevAccount]) {
        self.accounts = accounts
        _settings = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(
            title: SettingsSubpage.notificationAccounts.title,
            subtitle: String(
                localized: "Turn something off for one account. What is off on the page before stays off for all.",
                bundle: .module
            )
        ) {
            SettingsGroupStack {
                SettingsAccountOptions(accounts: accounts, options: options)
            }
        }
    }

    private var options: [SettingsAccountOption] {
        var options = [
            SettingsAccountOption(title: String(localized: "Alerts", bundle: .module)) {
                binding($0, \.notificationsEnabled)
            },
            SettingsAccountOption(title: NotificationSection.soundTitle) { binding($0, \.soundEnabled) },
        ]
        // Every other count includes all accounts or only the Inbox.
        if settings.badgeEnabled, settings.badgePolicy == .selectedSources {
            options.append(SettingsAccountOption(title: String(localized: "Unread count", bundle: .module)) {
                binding($0, \.badgeEnabled)
            })
        }
        return options
    }

    private func binding(
        _ accountID: BrevAccount.ID,
        _ choice: WritableKeyPath<NotificationSettings.AccountOverride, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { settings.accountOverride(for: accountID)[keyPath: choice] },
            set: { isOn in
                $settings.update {
                    var override = $0.accountOverride(for: accountID)
                    override[keyPath: choice] = isOn
                    $0.accountOverrides[accountID] = override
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
