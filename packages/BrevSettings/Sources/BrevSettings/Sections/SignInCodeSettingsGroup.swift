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

/// Per-account consent for the sign-in panel (ADR-0088 decision 11).
///
/// Both opt-ins default off and are stored only in the given local
/// defaults — never in backup or iCloud sync. Accounts whose backend does
/// not advertise a trusted sign-in assessment show why they cannot be
/// enabled instead of a switch that silently does nothing.
struct SignInCodeSettingsGroup: View {
    @Environment(\.brevTheme) private var theme

    let accounts: [BrevAccount]
    /// Whether the account's backend advertises
    /// `.trustedSignInAssessment`.
    let isAvailable: (BrevAccount.ID) -> Bool
    /// Whether to display inline sender authentication verification guidance
    /// on eligible account cards even before a toggle is enabled.
    let showsVerificationGuidance: Bool
    /// Whether the account has somewhere to archive to (an Archive or All Mail
    /// folder); Archive is offered as a post-use action only when it does.
    let isArchiveAvailable: (BrevAccount.ID) async -> Bool?
    /// Called after a consent change so the arrival controller can cancel
    /// pending work for the account.
    var onChange: (BrevAccount.ID) -> Void = { _ in }
    @State private var settings: SignInCodeSettings
    /// Missing or nil means not known yet (for example the account is not connected).
    @State private var archiveAvailability: [BrevAccount.ID: Bool] = [:]
    private let defaults: UserDefaults

    init(
        accounts: [BrevAccount],
        settingsStore: SettingsPersistenceStore,
        isAvailable: @escaping (BrevAccount.ID) -> Bool,
        isArchiveAvailable: @escaping (BrevAccount.ID) async -> Bool? = { _ in false },
        showsVerificationGuidance: Bool = false,
        onChange: @escaping (BrevAccount.ID) -> Void = { _ in }
    ) {
        self.accounts = accounts
        self.isAvailable = isAvailable
        self.isArchiveAvailable = isArchiveAvailable
        self.showsVerificationGuidance = showsVerificationGuidance
        self.onChange = onChange
        defaults = settingsStore.defaults
        _settings = State(initialValue: SignInCodeSettings.load(from: settingsStore.defaults))
    }

    var body: some View {
        SettingsGroup(
            title: String(localized: "Sign-in codes and links", bundle: .module),
            subtitle: String(
                localized: "Shows a one-time code or sign-in link on screen the moment it arrives. For eligible new messages Brev reads the message body over the account's own connection, and codes may appear over other apps. Nothing is stored, logged, or synced.",
                bundle: .module
            ),
            symbolName: "key.viewfinder"
        ) {
            SettingsRowStack {
                if accounts.isEmpty {
                    SettingsInfoCallout(
                        symbolName: "person.crop.circle.badge.questionmark",
                        message: String(localized: "Connect an account to turn this on per mailbox.", bundle: .module),
                        tone: .info
                    )
                } else {
                    ForEach(accounts) { account in
                        accountCard(account)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func accountCard(_ account: BrevAccount) -> some View {
        #if os(macOS)
        // Plain rows on the group's grid: the account's badge row, then its
        // options indented to the row text edge.
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            SettingsRowLabel(
                symbolName: "envelope",
                title: account.displayName.isEmpty ? account.emailAddress : account.displayName,
                subtitle: account.emailAddress,
                account: account
            )
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                accountOptions(account)
            }
            .settingsStackedControl()
        }
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(account.displayName.isEmpty ? account.emailAddress : account.displayName)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                Text(account.emailAddress)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            accountOptions(account)
        }
        .padding(BrevSpacing.md)
        .settingsInlineSurface()
        #endif
    }

    @ViewBuilder
    private func accountOptions(_ account: BrevAccount) -> some View {
        if isAvailable(account.id) {
            SettingsToggleRow(
                symbolName: "number",
                title: String(localized: "Show one-time codes", bundle: .module),
                subtitle: String(localized: "Copy a sign-in code without opening the message.", bundle: .module),
                isOn: binding(account.id, codes: true)
            )
            SettingsToggleRow(
                symbolName: "link",
                title: String(localized: "Show sign-in links", bundle: .module),
                subtitle: String(localized: "Open a sign-in link after seeing its real destination.", bundle: .module),
                isOn: binding(account.id, codes: false)
            )
            SettingsPickerRow(
                symbolName: "tray.and.arrow.down",
                title: String(localized: "After using a code or link", bundle: .module),
                subtitle: String(
                    localized: "What happens to the message after you copy the code or open the link. Dismissing the panel never changes it.",
                    bundle: .module
                ),
                selection: afterUseBinding(account.id)
            ) {
                Text("Leave unchanged", bundle: .module).tag(SignInCodeSettings.AfterUseAction.leaveUnchanged)
                Text("Mark as read", bundle: .module).tag(SignInCodeSettings.AfterUseAction.markRead)
                if archiveAvailability[account.id] == true
                    || (archiveAvailability[account.id] == nil
                        && settings.accountOverride(for: account.id).afterUse == .archive) {
                    Text("Archive", bundle: .module).tag(SignInCodeSettings.AfterUseAction.archive)
                }
            }
            .task(id: account.id) {
                archiveAvailability[account.id] = await isArchiveAvailable(account.id)
            }
            let current = settings.accountOverride(for: account.id)
            if showsVerificationGuidance || current.codesEnabled || current.linksEnabled {
                SettingsInfoCallout(
                    symbolName: "checkmark.shield",
                    message: String(
                        localized: "Brev checks trusted sender authentication headers (DMARC alignment) before reading a message body and skips messages that fail or lack verification.",
                        bundle: .module
                    ),
                    tone: .info
                )
            }
        } else {
            SettingsInfoCallout(
                symbolName: "lock.shield",
                message: String(
                    localized: "Not available for this account yet. Brev only enables this where the provider's sender checks have been verified.",
                    bundle: .module
                ),
                tone: .info
            )
        }
    }

    /// A stored Archive choice shows as Leave unchanged only once the account is
    /// known to have no Archive destination; while that is unknown it shows as stored.
    private func afterUseBinding(_ accountID: BrevAccount.ID) -> Binding<SignInCodeSettings.AfterUseAction> {
        Binding(
            get: {
                let stored = settings.accountOverride(for: accountID).afterUse
                return stored == .archive && archiveAvailability[accountID] == false ? .leaveUnchanged : stored
            },
            set: { action in
                let current = settings.accountOverride(for: accountID)
                settings.setAccountOverride(
                    accountID: accountID,
                    codesEnabled: current.codesEnabled,
                    linksEnabled: current.linksEnabled,
                    afterUse: action
                )
                settings.save(to: defaults)
            }
        )
    }

    private func binding(_ accountID: BrevAccount.ID, codes: Bool) -> Binding<Bool> {
        Binding(
            get: {
                let override = settings.accountOverride(for: accountID)
                return codes ? override.codesEnabled : override.linksEnabled
            },
            set: { isOn in
                let current = settings.accountOverride(for: accountID)
                settings.setAccountOverride(
                    accountID: accountID,
                    codesEnabled: codes ? isOn : current.codesEnabled,
                    linksEnabled: codes ? current.linksEnabled : isOn
                )
                settings.save(to: defaults)
                onChange(accountID)
            }
        )
    }
}
