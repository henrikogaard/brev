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
    @State private var settings: SignInCodeSettings
    /// Missing or nil means not known yet (for example the account is not connected).
    @State private var archiveAvailability: [BrevAccount.ID: Bool] = [:]

    private let accounts: [BrevAccount]
    /// Whether the account's backend advertises `.trustedSignInAssessment`.
    private let isAvailable: (BrevAccount.ID) -> Bool
    /// Whether the account has somewhere to archive to (an Archive or All Mail
    /// folder); Archive is offered as a post-use action only when it does.
    private let isArchiveAvailable: (BrevAccount.ID) async -> Bool?
    /// Called after a consent change so the arrival controller can cancel
    /// pending work for the account.
    private let onChange: (BrevAccount.ID) -> Void
    private let defaults: UserDefaults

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
        defaults = settingsStore.defaults
        _settings = State(initialValue: SignInCodeSettings.load(from: settingsStore.defaults))
    }

    static let title = String(localized: "Sign-in codes and links", bundle: .module)
    private static let codesTitle = String(localized: "Codes", bundle: .module)
    private static let linksTitle = String(localized: "Links", bundle: .module)
    private static let afterUseTitle = String(localized: "After use", bundle: .module)

    /// What the user agrees to (ADR-0088): the message is read, by whom it has
    /// to be sent, where the code may show and that nothing is kept.
    private static let consent = String(
        localized: "Shows a one-time code or sign-in link as soon as it arrives, even over other apps. To find it, Brev reads new messages, but only when the provider has verified the sender. Nothing is stored.",
        bundle: .module
    )

    var body: some View {
        SettingsGroup(title: Self.title, subtitle: Self.consent, symbolName: "key.viewfinder") {
            SettingsAccountOptions(
                accounts: accounts,
                options: [
                    SettingsAccountOption(title: Self.codesTitle) { binding($0, codes: true) },
                    SettingsAccountOption(title: Self.linksTitle) { binding($0, codes: false) },
                ],
                note: { account in
                    isAvailable(account.id) ? nil : String(localized: "Not available for this account yet", bundle: .module)
                },
                explanation: Self.consent,
                extraTitle: Self.afterUseTitle,
                extra: { account in
                    afterUsePicker(account)
                        .task { archiveAvailability[account.id] = await isArchiveAvailable(account.id) }
                }
            )
        }
    }

    @ViewBuilder
    private func afterUsePicker(_ account: BrevAccount) -> some View {
        let current = settings.accountOverride(for: account.id)
        let picker = Picker(selection: afterUseBinding(account.id)) {
            Text("Keep the message as it is", bundle: .module).tag(SignInCodeSettings.AfterUseAction.leaveUnchanged)
            Text("Mark as read", bundle: .module).tag(SignInCodeSettings.AfterUseAction.markRead)
            if archiveAvailability[account.id] == true
                || (archiveAvailability[account.id] == nil && current.afterUse == .archive) {
                Text("Archive", bundle: .module).tag(SignInCodeSettings.AfterUseAction.archive)
            }
        } label: {
            Text(verbatim: Self.afterUseTitle)
        }
        #if os(macOS)
        picker
            .labelsHidden()
            .fixedSize()
            .disabled(!current.codesEnabled && !current.linksEnabled)
            .accessibilityLabel(Text("After use, \(account.emailAddress)", bundle: .module))
        #else
        picker
        #endif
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
