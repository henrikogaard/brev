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
import SwiftUI

/// Which accounts may show one-time codes and sign-in links as they arrive (ADR-0088 decision 11).
///
/// Every choice starts off and is stored only on this device, never in a backup or
/// iCloud. An account whose mail service does not let Brev check the sender says so,
/// instead of having a switch that does nothing.
struct SignInCodesSection: View {
    @StoredSettings private var settings: SignInCodeSettings
    /// Missing or nil means not known yet, for example while the account is not connected.
    @State private var archiveAvailability: [BrevAccount.ID: Bool] = [:]

    private let accounts: [BrevAccount]
    private let isAvailable: (BrevAccount.ID) -> Bool
    private let isArchiveAvailable: (BrevAccount.ID) async -> Bool?
    private let onChange: (BrevAccount.ID) -> Void

    /// - Parameters:
    ///   - isAvailable: Whether the account's backend advertises `.trustedSignInAssessment`.
    ///   - isArchiveAvailable: Whether the account has an Archive or All Mail folder. Archive is a
    ///     choice for used codes only when it does.
    ///   - onChange: Called after consent changes, so the arrival controller can cancel work for the account.
    init(
        accounts: [BrevAccount],
        settingsStore: SettingsPersistenceStore,
        isAvailable: @escaping (BrevAccount.ID) -> Bool,
        isArchiveAvailable: @escaping (BrevAccount.ID) async -> Bool? = { _ in false },
        onChange: @escaping (BrevAccount.ID) -> Void = { _ in }
    ) {
        self.accounts = accounts
        self.isAvailable = isAvailable
        self.isArchiveAvailable = isArchiveAvailable
        self.onChange = onChange
        _settings = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(
            title: SettingsSubpage.signInCodes.title,
            subtitle: String(
                localized: "Shows a one-time code or a sign-in link on screen the moment it arrives, also over other apps.",
                bundle: .module
            )
        ) {
            SettingsGroupStack {
                if accounts.isEmpty {
                    SettingsFootnote(String(localized: "Connect an account to turn this on per mailbox.", bundle: .module))
                }
                ForEach(accounts) { account in
                    SettingsGroup(title: AccountsSectionPresentation.title(for: account)) {
                        if isAvailable(account.id) {
                            choices(for: account.id)
                        } else {
                            SettingsEmptyRow(String(
                                localized: "Not available for this account yet. Brev only enables this where the provider's sender checks have been verified.",
                                bundle: .module
                            ))
                        }
                    }
                }
                SettingsFootnote(String(
                    localized: "Brev reads a new message over the account's own connection, and only after the mail service has confirmed who sent it. Nothing is stored, logged or synced.",
                    bundle: .module
                ), endsPage: true)
            }
        }
    }

    @ViewBuilder
    private func choices(for accountID: BrevAccount.ID) -> some View {
        SettingsToggleRow(
            title: String(localized: "Show one-time codes", bundle: .module),
            subtitle: String(localized: "Copy a sign-in code without opening the message.", bundle: .module),
            isOn: consent(accountID, codes: true)
        )
        SettingsToggleRow(
            title: String(localized: "Show sign-in links", bundle: .module),
            subtitle: String(localized: "Open a sign-in link after seeing its real destination.", bundle: .module),
            isOn: consent(accountID, codes: false)
        )
        SettingsPickerRow(
            title: settingsText(
                mac: String(localized: "After using a code or link", bundle: .module),
                phone: String(localized: "After use", bundle: .module)
            ),
            subtitle: String(
                localized: "What happens to the message after you copy the code or open the link. Dismissing the panel never changes it.",
                bundle: .module
            ),
            selection: afterUse(accountID)
        ) {
            Text("Leave unchanged", bundle: .module).tag(SignInCodeSettings.AfterUseAction.leaveUnchanged)
            Text("Mark as read", bundle: .module).tag(SignInCodeSettings.AfterUseAction.markRead)
            if archiveAvailability[accountID] == true
                || (archiveAvailability[accountID] == nil
                    && settings.accountOverride(for: accountID).afterUse == .archive) {
                Text("Archive", bundle: .module).tag(SignInCodeSettings.AfterUseAction.archive)
            }
        }
        .task(id: accountID) {
            archiveAvailability[accountID] = await isArchiveAvailable(accountID)
        }
    }

    /// A stored Archive choice shows as Leave unchanged only once the account is
    /// known to have no Archive destination; while that is unknown it shows as stored.
    private func afterUse(_ accountID: BrevAccount.ID) -> Binding<SignInCodeSettings.AfterUseAction> {
        Binding(
            get: {
                let stored = settings.accountOverride(for: accountID).afterUse
                return stored == .archive && archiveAvailability[accountID] == false ? .leaveUnchanged : stored
            },
            set: { action in
                $settings.update {
                    let current = $0.accountOverride(for: accountID)
                    $0.setAccountOverride(
                        accountID: accountID,
                        codesEnabled: current.codesEnabled,
                        linksEnabled: current.linksEnabled,
                        afterUse: action
                    )
                }
            }
        )
    }

    private func consent(_ accountID: BrevAccount.ID, codes: Bool) -> Binding<Bool> {
        Binding(
            get: {
                let current = settings.accountOverride(for: accountID)
                return codes ? current.codesEnabled : current.linksEnabled
            },
            set: { isOn in
                $settings.update {
                    let current = $0.accountOverride(for: accountID)
                    $0.setAccountOverride(
                        accountID: accountID,
                        codesEnabled: codes ? isOn : current.codesEnabled,
                        linksEnabled: codes ? current.linksEnabled : isOn
                    )
                }
                onChange(accountID)
            }
        )
    }
}
