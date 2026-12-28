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
import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

// MARK: - Presentation

enum FetchSchedulePresentation {
    /// Summary shown beneath the interval picker in the fetch group.
    static func intervalSubtitle(_ interval: FetchInterval) -> String {
        switch interval {
        case .manual:
            #if os(macOS)
            return String(
                localized: "No scheduled checks. New mail can still arrive when the server announces it.",
                bundle: .module
            )
            #else
            return String(localized: "Only check when you pull to refresh or press Get Mail.", bundle: .module)
            #endif
        default:
            return interval.subtitle
        }
    }
}

enum AccountsSectionPresentation {
    /// Human name first; the address only when the account has no display name.
    static func title(for account: BrevAccount) -> String {
        account.displayName.isEmpty ? account.emailAddress : account.displayName
    }

    /// The line under the name: the address, unless the name already is it, and what the account is used for.
    static func detail(for account: BrevAccount, sources: [PIMSource]) -> String {
        let kinds = Set(sources.filter { $0.linkedAccountID == account.id && $0.syncEnabled }.map(\.kind))
        let uses = [String(localized: "Mail", bundle: .module)]
            + PIMSourceKind.allCases.filter(kinds.contains).map(\.settingsTitle)
        let parts = account.displayName.isEmpty ? [] : [account.emailAddress]
        return (parts + [uses.joined(separator: ", ")]).joined(separator: " · ")
    }

    /// Removal-dialog copy. Lists linked PIM sources so the user sees what
    /// is removed with the account; the empty case keeps the historical
    /// single-line message (ADR-0072). Both end with what only this device has.
    static func removalMessage(_ consequences: AccountLeavingConsequences) -> String {
        guard !consequences.linkedSources.isEmpty else {
            return message(
                String(
                    localized: "Brev removes this account from the local app. Server mail is not deleted.",
                    bundle: .module
                ),
                consequences
            )
        }
        let names = consequences.linkedSources.map(\.displayName).joined(separator: ", ")
        return message(
            String(
                localized: "Brev removes this account from the local app. Server mail is not deleted. Linked sources: \(names). They and their unsent drafts are removed too; provider data is never deleted.",
                bundle: .module
            ),
            consequences
        )
    }

    /// Sign-out dialog copy. Signing out deletes the same local data as removing the account.
    static func signOutMessage(_ consequences: AccountLeavingConsequences) -> String {
        message(
            String(localized: "You will need to sign in again to read this account's mail in Brev.", bundle: .module),
            consequences
        )
    }

    /// Both dialogs revoke Brev's access at Google for a Google account, and Google then ends it for every
    /// Brev app the account is signed in to.
    private static func message(_ message: String, _ consequences: AccountLeavingConsequences) -> String {
        guard consequences.affectsOtherDevices else { return consequences.unsyncedChanges.appended(to: message) }
        let notice = String(
            localized: "If you use Brev with this Google account on other devices, you may need to sign in again there.",
            bundle: .module
        )
        return consequences.unsyncedChanges.appended(to: "\(message) \(notice)")
    }
}

/// What someone loses by signing out of an account or removing it, for the question Brev asks first.
struct AccountLeavingConsequences {
    var linkedSources: [PIMSource] = []
    /// Whether Brev may be signed out of the account on other devices too.
    var affectsOtherDevices = false
    var unsyncedChanges = AccountUnsyncedChanges()
}

/// What only this device has for an account. Removing the account or signing out deletes it.
struct AccountUnsyncedChanges: Equatable, Sendable {
    /// Drafts and queued mail changes. `nil` when the account is not running, so Brev
    /// cannot count them.
    var mail: Int? = 0
    /// Queued calendar, contact and task changes in the sources linked to the account.
    var linkedSources = 0

    @MainActor
    static func load(
        backend: (any MailBackend)?,
        linkedSources: [PIMSource],
        linkedSourceCount: ([PIMSource.ID]) async -> Int
    ) async -> AccountUnsyncedChanges {
        await AccountUnsyncedChanges(
            mail: backend?.unsyncedChangeCount(),
            linkedSources: linkedSourceCount(linkedSources.map(\.id))
        )
    }

    func appended(to message: String) -> String {
        var sentences = [message]
        if let mail {
            if mail > 0 {
                sentences.append(String(
                    localized: "\(mail) mail drafts and changes exist only on this device and will be lost.",
                    bundle: .module
                ))
            }
        } else {
            sentences.append(String(
                localized: "Brev cannot count this account's unsynced mail right now. Drafts and changes that exist only on this device will be lost.",
                bundle: .module
            ))
        }
        if linkedSources > 0 {
            sentences.append(String(
                localized: "\(linkedSources) unsynced calendar, contact and task changes will be lost.",
                bundle: .module
            ))
        }
        return sentences.joined(separator: " ")
    }
}

struct AccountMailboxRowPresentation: Equatable {
    let isEnabled: Bool
    /// False for the last mailbox that is on. At least one stays.
    let canToggle: Bool
    let isDefault: Bool
}

/// A mailbox that can be the default of an account.
struct AccountDefaultMailboxChoice: Equatable {
    let mailboxID: String
    let title: String
    let isSelected: Bool
}

enum AccountMailboxSelectionPresentation {
    /// Enabled mailboxes of one account as a pick-one list. A disabled mailbox
    /// can never be the default, so it is absent.
    static func defaultChoices(
        accountID: BrevAccount.ID,
        mailboxes: [Mailbox],
        availableSourceIDs: [MailSourceID],
        preferences: MailboxSourcePreferences
    ) -> [AccountDefaultMailboxChoice] {
        mailboxes.compactMap { mailbox in
            let sourceID = MailSourceID(accountID: accountID, mailboxID: mailbox.id)
            let row = Self.row(sourceID: sourceID, availableSourceIDs: availableSourceIDs, preferences: preferences)
            guard row.isEnabled else { return nil }
            return AccountDefaultMailboxChoice(
                mailboxID: mailbox.id,
                title: title(of: mailbox),
                isSelected: row.isDefault
            )
        }
    }

    static func row(
        sourceID: MailSourceID,
        availableSourceIDs: [MailSourceID],
        preferences: MailboxSourcePreferences
    ) -> AccountMailboxRowPresentation {
        let enabled = MailboxSourcePreferencesPolicy.enabledSourceIDs(
            availableSourceIDs: availableSourceIDs,
            preferences: preferences
        )
        let isEnabled = enabled.contains(sourceID)
        return AccountMailboxRowPresentation(
            isEnabled: isEnabled,
            canToggle: !isEnabled || enabled.count > 1,
            isDefault: sourceID == MailboxSourcePreferencesPolicy.defaultSourceID(
                availableSourceIDs: availableSourceIDs,
                preferences: preferences
            )
        )
    }

    static func title(of mailbox: Mailbox) -> String {
        mailbox.displayName.isEmpty ? mailbox.email : mailbox.displayName
    }
}

// MARK: - Page

/// The accounts Brev is signed in to, each a row that opens its own page, and
/// how often all of them look for new mail.
struct AccountsSection: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let model: AccountsSettingsModel
    /// Calendar, contact and task sources. Nil in sessions without them.
    let sourceModel: PIMSourceSettingsModel?

    private let settingsStore: SettingsPersistenceStore
    private let restoredStore: PendingRestoredAccountsStore
    @State private var restoredEntries: [AccountBackupEntry] = []
    @State private var restoredEntryPendingRemoval: AccountBackupEntry?
    @State private var fetchSettings: FetchScheduleSettings
    @State private var gmailInstantPushEnabled: Bool

    init(
        model: AccountsSettingsModel,
        sourceModel: PIMSourceSettingsModel? = nil,
        settingsStore: SettingsPersistenceStore = .standard,
        restoredStore: PendingRestoredAccountsStore = .init()
    ) {
        self.model = model
        self.sourceModel = sourceModel
        self.settingsStore = settingsStore
        self.restoredStore = restoredStore
        _fetchSettings = State(initialValue: settingsStore.fetchScheduleSettings())
        _gmailInstantPushEnabled = State(initialValue: GmailInstantPushPreference.isEnabled(in: settingsStore.defaults))
    }

    var body: some View {
        SectionScaffold(title: SettingsPage.accounts.title) {
            SettingsGroupStack {
                accountsGroup
                restoredAccountsGroup
                fetchGroup
                if sourceModel != nil {
                    SettingsGroup {
                        SettingsNavigationRow(
                            SettingsSubpage.otherSources.title,
                            subtitle: String(
                                localized: "Choose calendars and lists, or add a source without a mail account",
                                bundle: .module
                            ),
                            to: .otherSources
                        )
                    }
                }
            }
        }
        .task(id: model.accounts.map(\.id)) { await model.load() }
        .loadsPIMSources(sourceModel)
        .task { restoredEntries = restoredStore.entries() }
        // Dedicated store notification — a blanket UserDefaults observer
        // would re-decode the pending list on every unrelated defaults write.
        .onReceive(NotificationCenter.default.publisher(for: .brevPendingRestoredAccountsDidChange)) { _ in
            restoredEntries = restoredStore.entries()
        }
        .confirmationDialog(
            String(localized: "Remove restored account?", bundle: .module),
            isPresented: Binding(
                get: { restoredEntryPendingRemoval != nil },
                set: { if !$0 { restoredEntryPendingRemoval = nil } }
            ),
            presenting: restoredEntryPendingRemoval
        ) { entry in
            Button(String(localized: "Remove \(entry.account.emailAddress)", bundle: .module), role: .destructive) {
                restoredStore.remove(accountID: entry.account.id)
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: { _ in
            Text("Brev forgets this restored account. You can add it again later.", bundle: .module)
        }
    }

    // MARK: - Accounts

    private var accountsGroup: some View {
        #if os(iOS)
        SettingsGroup {
            accountRows
            addAccountButton
        }
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            SettingsGroup { accountRows }
            addAccountButton
        }
        #endif
    }

    @ViewBuilder
    private var accountRows: some View {
        if model.accounts.isEmpty {
            Text("No accounts signed in.", bundle: .module)
                .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                .foregroundStyle(theme.textSecondary.color)
        } else {
            ForEach(model.accounts) { account in
                SettingsNavigationRow(value: isDefault(account) ? Self.defaultTag : "", to: .account(account.id)) {
                    accountLabel(account)
                }
            }
        }
    }

    private static let defaultTag = String(localized: "Default", bundle: .module)

    /// One account needs no tag to tell it apart from the others.
    private func isDefault(_ account: BrevAccount) -> Bool {
        model.accounts.count > 1 && account.id == model.currentAccountID
    }

    private func accountLabel(_ account: BrevAccount) -> some View {
        HStack(spacing: BrevSpacing.md) {
            // At accessibility sizes the badge would squeeze the address into a column.
            if !dynamicTypeSize.isAccessibilitySize {
                SettingsAccountBadge(account: account, diameter: Self.badgeDiameter)
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: AccountsSectionPresentation.title(for: account))
                    .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                    .foregroundStyle(theme.textPrimary.color)
                Text(verbatim: AccountsSectionPresentation.detail(for: account, sources: sourceModel?.sources ?? []))
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                if let conflicts = ConflictReviewPresentation.reviewButtonTitle(
                    conflictCount: model.conflicts[account.id]?.count ?? 0
                ) {
                    Text(verbatim: conflicts)
                        .brevFont(.callout)
                        .foregroundStyle(theme.warning.color)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private static let badgeDiameter: CGFloat = {
        #if os(iOS)
        36
        #else
        28
        #endif
    }()

    @ViewBuilder
    private var addAccountButton: some View {
        if model.isAddAvailable {
            SettingsButton(
                model.isAdding
                    ? String(localized: "Adding…", bundle: .module)
                    : String(localized: "Add account", bundle: .module),
                systemImage: SettingsButton.addSymbol
            ) {
                model.add()
            }
            .disabled(model.isBusy)
        }
    }

    // MARK: - Restored accounts

    /// Accounts parked by a backup restore until the user signs in again
    /// (ADR-0076 decision 5). Entries whose email is already signed in are
    /// hidden — restore drops them, and a later manual sign-in removes the
    /// row without touching the store.
    @ViewBuilder
    private var restoredAccountsGroup: some View {
        let entries = restoredEntries.filter { entry in
            !model.accounts.contains {
                $0.emailAddress.caseInsensitiveCompare(entry.account.emailAddress) == .orderedSame
            }
        }
        if !entries.isEmpty {
            SettingsGroup(
                title: String(localized: "Restored accounts — sign in to finish", bundle: .module),
                subtitle: String(
                    localized: "Backups never include passwords. Sign in to reconnect each account.",
                    bundle: .module
                )
            ) {
                ForEach(entries) { restoredAccountRow($0) }
            }
        }
    }

    @ViewBuilder
    private func restoredAccountRow(_ entry: AccountBackupEntry) -> some View {
        let label = SettingsRowLabel(
            title: AccountsSectionPresentation.title(for: entry.account),
            subtitle: [entry.account.emailAddress, entry.account.backendDisplayName].joined(separator: " · ")
        )
        let signIn = SettingsButton(String(localized: "Sign in", bundle: .module)) {
            model.actions.signInRestored(entry)
        }
        #if os(iOS)
        label.accessibilityElement(children: .combine)
        signIn
        SettingsButton(String(localized: "Remove", bundle: .module), style: .destructive) {
            restoredEntryPendingRemoval = entry
        }
        #else
        HStack(spacing: BrevSpacing.sm) {
            label.frame(maxWidth: .infinity, alignment: .leading)
            signIn
            SettingsDeleteButton(label: String(localized: "Remove \(entry.account.emailAddress)", bundle: .module)) {
                restoredEntryPendingRemoval = entry
            }
        }
        #endif
    }

    // MARK: - Fetching

    private var hasGmail: Bool {
        model.accounts.contains { $0.backendIdentifier == BrevAccount.gmailAPIBackendIdentifier }
    }

    private var fetchNote: String {
        let interval = FetchSchedulePresentation.intervalSubtitle(fetchSettings.interval)
        guard hasGmail else { return interval }
        return interval + " " + String(
            localized: "Instant Gmail push keeps a read-only connection to imap.gmail.com open with your Google sign-in, so mail arrives in 1–2 seconds instead of up to 20.",
            bundle: .module
        )
    }

    private var fetchGroup: some View {
        SettingsGroup(title: String(localized: "Fetching", bundle: .module), subtitle: settingsPhoneNote(fetchNote)) {
            SettingsPickerRow(
                title: String(localized: "Check for new mail", bundle: .module),
                subtitle: FetchSchedulePresentation.intervalSubtitle(fetchSettings.interval),
                selection: Binding(
                    get: { fetchSettings.interval },
                    set: { interval in
                        fetchSettings.interval = interval
                        settingsStore.save(fetchSettings)
                    }
                )
            ) {
                ForEach(FetchInterval.allCases) { interval in
                    Text(interval.title).tag(interval)
                }
            }

            if hasGmail {
                SettingsToggleRow(
                    title: String(localized: "Instant Gmail push (IMAP IDLE)", bundle: .module),
                    subtitle: String(
                        localized: "Opens a direct read-only IDLE connection to imap.gmail.com using your Google sign-in for ~1–2 second delivery instead of 20-second API checks.",
                        bundle: .module
                    ),
                    isOn: Binding(
                        get: { gmailInstantPushEnabled },
                        set: { isOn in
                            gmailInstantPushEnabled = isOn
                            GmailInstantPushPreference.setEnabled(isOn, in: settingsStore.defaults)
                        }
                    ),
                    isEnabled: fetchSettings.interval == .automatic
                )
            }
        }
    }
}
