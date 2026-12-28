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
#if os(iOS)
import UIKit
#endif

/// Which new mail interrupts, how, and when Brev stays quiet.
struct NotificationSection: View {
    @Environment(\.brevTheme) private var theme
    @StoredSettings private var settings: NotificationSettings
    @State private var signInCodes: SignInCodeSettings
    @State private var authorizationStatus: BrevSettingsNotificationAuthStatus = .notDetermined
    @State private var isRequestingAuthorization = false
    @State private var lastTestResult: String?

    private let settingsStore: SettingsPersistenceStore
    private let accounts: [BrevAccount]
    private let authorizationStatusProvider: () async -> BrevSettingsNotificationAuthStatus

    /// - Parameter authorizationStatus: Reads the system permission; tests inject a fixed status
    ///   because the notification center is unavailable in a test host.
    init(
        settingsStore: SettingsPersistenceStore = .standard,
        accounts: [BrevAccount] = [],
        authorizationStatus: @escaping () async -> BrevSettingsNotificationAuthStatus = {
            let systemSettings = await UNUserNotificationCenter.current().notificationSettings()
            return BrevSettingsNotificationAuthStatus.map(systemSettings.authorizationStatus)
        }
    ) {
        self.settingsStore = settingsStore
        self.accounts = accounts
        authorizationStatusProvider = authorizationStatus
        _settings = StoredSettings(settingsStore)
        _signInCodes = State(initialValue: SignInCodeSettings.load(from: settingsStore.defaults))
    }

    var body: some View {
        SectionScaffold(title: SettingsPage.notifications.title) {
            SettingsGroupStack {
                alertGroup
                moreGroup
            }
        }
        .task { await refreshAuthorizationStatus() }
        // The pages below this one change what these rows say.
        .onAppear {
            $settings.reload()
            signInCodes = SignInCodeSettings.load(from: settingsStore.defaults)
        }
    }

    // MARK: - New mail

    private var alertGroup: some View {
        SettingsGroup(subtitle: NotificationPanePresentation.deliveryFooter(platform: .current)) {
            SettingsToggleRow(
                title: String(localized: "Enable notifications", bundle: .module),
                isOn: $settings.notificationsEnabled.onSet { isOn in
                    postChange()
                    guard isOn else { return }
                    Task {
                        await requestAuthorization()
                        postChange()
                    }
                }
            )
            // Permission only matters while it is missing.
            if !canFireTestNotification {
                authorizationRow
            }
            alertRows
            SettingsPickerRow(
                title: NotificationPanePresentation.badgeTitle(platform: .current),
                subtitle: badge.wrappedValue == .selectedSources ? NotificationBadgePolicy.selectedSources.subtitle : "",
                selection: badge
            ) {
                ForEach(NotificationBadgePolicy.allCases, id: \.self) { policy in
                    Text(policy.title).tag(policy)
                }
            }
            #if os(macOS)
            SettingsToggleRow(
                title: String(localized: "Show new-mail drop-down panel", bundle: .module),
                subtitle: String(
                    localized: "A small panel at the top of the screen, with Archive, Mark as read and Reply.",
                    bundle: .module
                ),
                isOn: $settings.newMailPanelEnabled.onSet { _ in postChange() }
            )
            #endif
            if canFireTestNotification {
                testRow
            }
        }
    }

    @ViewBuilder
    private var alertRows: some View {
        let isEnabled = NotificationPanePresentation.dependentRowsEnabled(notificationsEnabled: settings.notificationsEnabled)
        SettingsPickerRow(
            title: String(localized: "Alert for", bundle: .module),
            subtitle: settings.alertFilter == .allInbox ? "" : settings.alertFilter.subtitle,
            selection: $settings.alertFilter
        ) {
            ForEach(NotificationAlertFilter.allCases) { filter in
                Text(filter.title).tag(filter)
            }
        }
        .disabled(!isEnabled)
        SettingsPickerRow(title: String(localized: "Sound", bundle: .module), selection: sound) {
            Text("None", bundle: .module).tag(NewMailSound?.none)
            ForEach(NewMailSound.allCases, id: \.self) { tone in
                Text(tone.title).tag(NewMailSound?.some(tone))
            }
        }
        .disabled(!isEnabled)
        SettingsToggleRow(
            title: String(localized: "Show message previews", bundle: .module),
            // The widget drops its stored previews at once (ADR-0083).
            isOn: $settings.showPreviews.onSet { _ in postChange() },
            isEnabled: isEnabled
        )
    }

    /// Whether mail makes a sound, and which one, as one choice.
    private var sound: Binding<NewMailSound?> {
        Binding(
            get: { settings.soundEnabled ? settings.newMailSound : nil },
            set: { tone in
                $settings.update {
                    $0.soundEnabled = tone != nil
                    if let tone { $0.newMailSound = tone }
                }
            }
        )
    }

    /// Whether the app icon has a number, and what it counts, as one choice.
    private var badge: Binding<NotificationBadgePolicy> {
        Binding(
            get: { settings.badgeEnabled ? settings.badgePolicy : .off },
            set: { policy in
                $settings.update {
                    $0.badgeEnabled = policy != .off
                    $0.badgePolicy = policy
                }
            }
        )
    }

    private func postChange() {
        NotificationCenter.default.post(name: .brevNotificationSettingsDidChange, object: nil)
    }

    // MARK: - Quiet hours and the pages below

    private var moreGroup: some View {
        SettingsGroup {
            SettingsToggleRow(
                title: String(localized: "Quiet hours", bundle: .module),
                subtitle: String(localized: "Mail still arrives, without alerts.", bundle: .module),
                isOn: $settings.quietHoursEnabled
            )
            if settings.quietHoursEnabled {
                hourRow(
                    String(localized: "Starts at", bundle: .module),
                    selection: $settings.quietHoursStart, label: settings.quietHoursStartLabel
                )
                hourRow(
                    String(localized: "Ends at", bundle: .module),
                    selection: $settings.quietHoursEnd, label: settings.quietHoursEndLabel
                )
            }
            SettingsNavigationRow(
                SettingsSubpage.notificationAccounts.title,
                value: settingsCount(accounts.count(where: hasOwnChoices)),
                to: .notificationAccounts
            )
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

    private func hourRow(_ title: String, selection: Binding<Int>, label: String) -> some View {
        SettingsPickerRow(title: title, selection: selection, selectionTitle: label) {
            ForEach(0 ..< 24, id: \.self) { hour in
                Text(NotificationSettings.hourLabel(hour)).tag(hour)
            }
        }
    }

    private func hasOwnChoices(_ account: BrevAccount) -> Bool {
        let choice = settings.accountOverride(for: account.id)
        return !(choice.notificationsEnabled && choice.badgeEnabled && choice.soundEnabled)
    }

    // MARK: - Permission

    @ViewBuilder
    private var authorizationRow: some View {
        #if os(iOS)
        iOSAuthorizationRows
        #else
        macAuthorizationRow
        #endif
    }

    #if os(iOS)
    /// The permission state as a plain value row, followed by the one action
    /// it allows: ask, or jump to the app's page in the Settings app.
    @ViewBuilder
    private var iOSAuthorizationRows: some View {
        LabeledContent {
            Text(authorizationStatus.displayTitle)
                .foregroundStyle(theme.textSecondary.color)
        } label: {
            Text("Permission", bundle: .module)
                .foregroundStyle(theme.textPrimary.color)
        }
        .brevFont(.body)
        .accessibilityHint(NotificationPanePresentation.authorizationSubtitle(for: authorizationStatus, platform: .iOS))

        switch NotificationPanePresentation.authorizationAction(for: authorizationStatus) {
        case .requestAccess:
            Button {
                Task { await requestAuthorization() }
            } label: {
                Text(isRequestingAuthorization ? String(localized: "Requesting…", bundle: .module) : String(
                    localized: "Allow Notifications",
                    bundle: .module
                ))
            }
            .foregroundStyle(theme.accent.color)
            .disabled(isRequestingAuthorization)
        case .openSettings:
            Button {
                openAppSettings()
            } label: {
                Text("Open Settings", bundle: .module)
            }
            .foregroundStyle(theme.accent.color)
            .accessibilityHint(NotificationPanePresentation.authorizationSubtitle(for: .denied, platform: .iOS))
        case .none:
            EmptyView()
        }
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
    #endif

    private var macAuthorizationRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: BrevSpacing.md) {
                authorizationText
                Spacer(minLength: BrevSpacing.sm)
                authorizationActions
            }
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                authorizationText
                authorizationActions
                    .settingsStackedControl()
            }
        }
    }

    private var authorizationText: some View {
        SettingsRowLabel(
            symbolName: "checkmark.shield",
            title: String(localized: "Permission", bundle: .module),
            subtitle: authorizationStatus.displaySubtitle
        )
    }

    private var authorizationActions: some View {
        HStack(spacing: BrevSpacing.md) {
            statusPill
            if authorizationStatus == .notDetermined {
                SettingsButton(
                    isRequestingAuthorization
                        ? String(localized: "Requesting…", bundle: .module)
                        : String(localized: "Request Access", bundle: .module),
                    style: .primary
                ) {
                    Task { await requestAuthorization() }
                }
                .disabled(isRequestingAuthorization)
            }
        }
    }

    private var statusPill: some View {
        Text(authorizationStatus.displayTitle)
            .brevFont(.caption)
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.vertical, 2)
            .background(statusPillBackground)
            .foregroundStyle(theme.textPrimary.color)
            .clipShape(Capsule())
    }

    private var statusPillBackground: AnyShapeStyle {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return AnyShapeStyle(theme.success.color.opacity(0.25))
        case .denied:
            return AnyShapeStyle(theme.danger.color.opacity(0.25))
        case .notDetermined:
            return AnyShapeStyle(theme.textSecondary.color.opacity(0.25))
        }
    }

    // MARK: - Test

    private var testRow: some View {
        HStack(spacing: BrevSpacing.md) {
            SettingsButton(String(localized: "Test notification", bundle: .module)) {
                Task { await fireTestNotification() }
            }
            if let lastTestResult {
                Text(lastTestResult)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var canFireTestNotification: Bool {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined, .denied:
            return false
        }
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

    private func fireTestNotification() async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Brev test notification", bundle: .module)
        content.body = String(localized: "If you can read this, notifications are working.", bundle: .module)
        content.sound = settings.newMailSound.notificationSound(enabled: settings.notificationsEnabled && settings.soundEnabled)
        let request = UNNotificationRequest(
            identifier: "brev.test.\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
            lastTestResult = String(localized: "Delivered at \(Self.timestamp())", bundle: .module)
        } catch {
            lastTestResult = String(localized: "Failed: \(error.localizedDescription)", bundle: .module)
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        return formatter.string(from: Date())
    }
}

/// Which accounts may alert, count and make a sound.
struct NotificationAccountsSection: View {
    @StoredSettings private var settings: NotificationSettings
    private let accounts: [BrevAccount]

    init(settingsStore: SettingsPersistenceStore = .standard, accounts: [BrevAccount]) {
        self.accounts = accounts
        _settings = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.notificationAccounts.title) {
            SettingsGroupStack {
                if accounts.isEmpty {
                    SettingsFootnote(String(
                        localized: "Connect an account to customize notification scope per mailbox.", bundle: .module
                    ))
                }
                ForEach(accounts) { account in
                    SettingsGroup(title: AccountsSectionPresentation.title(for: account)) {
                        toggle(String(localized: "Notifications", bundle: .module), \.notificationsEnabled, of: account)
                        toggle(String(localized: "Sound", bundle: .module), \.soundEnabled, of: account)
                        toggle(NotificationPanePresentation.accountBadgeTitle, \.badgeEnabled, of: account)
                    }
                }
            }
        }
    }

    private func toggle(
        _ title: String,
        _ choice: WritableKeyPath<NotificationSettings.AccountOverride, Bool>,
        of account: BrevAccount
    ) -> some View {
        SettingsToggleRow(
            title: title,
            isOn: Binding(
                get: { settings.accountOverride(for: account.id)[keyPath: choice] },
                set: { isOn in
                    $settings.update {
                        var override = $0.accountOverride(for: account.id)
                        override[keyPath: choice] = isOn
                        $0.accountOverrides[account.id] = override
                    }
                }
            )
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

    public var displayTitle: String {
        switch self {
        case .notDetermined: return String(localized: "Not requested", bundle: .module)
        case .denied: return String(localized: "Denied", bundle: .module)
        case .authorized: return String(localized: "Authorized", bundle: .module)
        case .provisional: return String(localized: "Quiet delivery", bundle: .module)
        case .ephemeral: return String(localized: "App-clip only", bundle: .module)
        }
    }

    public var displaySubtitle: String {
        switch self {
        case .notDetermined:
            return String(localized: "Brev hasn't asked for permission yet.", bundle: .module)
        case .denied:
            return String(localized: "Open System Settings to allow notifications from Brev.", bundle: .module)
        case .authorized:
            return String(localized: "Alerts, sounds, and badges are enabled.", bundle: .module)
        case .provisional:
            return String(localized: "Notifications deliver quietly to Notification Center.", bundle: .module)
        case .ephemeral:
            return String(localized: "Allowed only while an app clip is active.", bundle: .module)
        }
    }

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
