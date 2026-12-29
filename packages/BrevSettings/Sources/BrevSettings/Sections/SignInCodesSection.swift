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

    private static let afterUseTitle = String(localized: "After use", bundle: .module)

    var body: some View {
        // What the user agrees to (ADR-0088): the message is read, by whom it has
        // to be sent, where the code may show and that nothing is kept.
        SectionScaffold(
            title: SettingsSubpage.signInCodes.title,
            subtitle: String(
                localized: "Shows a one-time code or sign-in link as soon as it arrives, even over other apps. To find it, Brev reads new messages, but only when the provider has verified the sender. Nothing is stored.",
                bundle: .module
            )
        ) {
            SettingsGroupStack {
                if accounts.isEmpty {
                    SettingsGroup { SettingsEmptyRow(String(localized: "No accounts yet.", bundle: .module)) }
                } else {
                    SettingsAccountOptions(
                        accounts: accounts,
                        options: [
                            SettingsAccountOption(title: String(localized: "Codes", bundle: .module)) {
                                consent($0, codes: true)
                            },
                            SettingsAccountOption(title: String(localized: "Links", bundle: .module)) {
                                consent($0, codes: false)
                            },
                        ],
                        note: { account in
                            isAvailable(account.id)
                                ? nil : String(localized: "Not available for this account yet", bundle: .module)
                        },
                        extraTitle: Self.afterUseTitle
                    ) { account in
                        afterUsePicker(account)
                            .task { archiveAvailability[account.id] = await isArchiveAvailable(account.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func afterUsePicker(_ account: BrevAccount) -> some View {
        let current = settings.accountOverride(for: account.id)
        #if os(macOS)
        Picker(selection: afterUse(account.id)) {
            afterUseChoices(account.id, stored: current.afterUse)
        } label: {
            Text(verbatim: Self.afterUseTitle)
        }
        .brevMenuPicker()
        .labelsHidden()
        .disabled(!current.codesEnabled && !current.linksEnabled)
        .accessibilityLabel(Text("After use, \(account.emailAddress)", bundle: .module))
        #else
        SettingsPickerRow(title: Self.afterUseTitle, selection: afterUse(account.id)) {
            afterUseChoices(account.id, stored: current.afterUse)
        }
        #endif
    }

    @ViewBuilder
    private func afterUseChoices(
        _ accountID: BrevAccount.ID, stored: SignInCodeSettings.AfterUseAction
    ) -> some View {
        Text("Do nothing", bundle: .module).tag(SignInCodeSettings.AfterUseAction.leaveUnchanged)
        Text("Mark as read", bundle: .module).tag(SignInCodeSettings.AfterUseAction.markRead)
        if archiveAvailability[accountID] == true || (archiveAvailability[accountID] == nil && stored == .archive) {
            Text("Archive", bundle: .module).tag(SignInCodeSettings.AfterUseAction.archive)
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
