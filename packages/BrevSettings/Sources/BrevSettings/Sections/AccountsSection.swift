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

// MARK: - Fetch schedule presentation helpers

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

struct AccountsSectionActionPresentation: Equatable {
    let title: String
    let isDisabled: Bool
}

struct AccountMailboxRowPresentation: Equatable {
    let isEnabled: Bool
    let canToggle: Bool
    let isDefault: Bool
    let defaultActionTitle: String
    let isDefaultActionDisabled: Bool
}

enum AccountRowLayoutKind: Equatable, Sendable {
    case horizontal
    case compact
}

enum AccountRowLayoutPlatform: Equatable, Sendable {
    case iOS
    case macOS
}

enum AccountRowLayoutPolicy {
    static func layout(
        for horizontalSizeClass: SettingsHorizontalSizeClass?,
        platform: AccountRowLayoutPlatform
    ) -> AccountRowLayoutKind {
        switch platform {
        case .iOS:
            .compact
        case .macOS:
            horizontalSizeClass == .compact ? .compact : .horizontal
        }
    }
}

enum AccountsSectionPresentation {
    /// Human name first; the address only when the account has no display name.
    static func title(for account: BrevAccount) -> String {
        account.displayName.isEmpty ? account.emailAddress : account.displayName
    }

    /// Whether an account offers per-mailbox switches (several mailboxes, or
    /// a load in flight or failed that the user should see).
    static func showsMailboxControls(mailboxCount: Int, isLoading: Bool, hasError: Bool) -> Bool {
        isLoading || hasError || mailboxCount > 1
    }

    static func showsAddAccountAction(isAddAccountAvailable: Bool) -> Bool {
        isAddAccountAvailable
    }

    static func addAccountAction(
        isAddingAccount: Bool,
        signingOutAccountIDs: Set<BrevAccount.ID>
    ) -> AccountsSectionActionPresentation {
        AccountsSectionActionPresentation(
            title: isAddingAccount ? String(localized: "Adding…", bundle: .module) : String(
                localized: "Add account",
                bundle: .module
            ),
            isDisabled: isAddingAccount || !signingOutAccountIDs.isEmpty
        )
    }

    static func signOutAction(
        accountID: BrevAccount.ID,
        isAddingAccount: Bool,
        signingOutAccountIDs: Set<BrevAccount.ID>
    ) -> AccountsSectionActionPresentation {
        AccountsSectionActionPresentation(
            title: signingOutAccountIDs.contains(accountID) ? String(localized: "Signing out…", bundle: .module) : String(
                localized: "Sign out",
                bundle: .module
            ),
            isDisabled: isAddingAccount || !signingOutAccountIDs.isEmpty
        )
    }

    static func setDefaultAction(
        accountID: BrevAccount.ID,
        currentAccountID: BrevAccount.ID?,
        isAddingAccount: Bool,
        signingOutAccountIDs: Set<BrevAccount.ID>
    ) -> AccountsSectionActionPresentation {
        let isCurrent = accountID == currentAccountID
        return AccountsSectionActionPresentation(
            title: isCurrent ? String(localized: "Default", bundle: .module) : String(localized: "Set default", bundle: .module),
            isDisabled: isCurrent || isAddingAccount || !signingOutAccountIDs.isEmpty
        )
    }

    static func removeAction(
        isAddingAccount: Bool,
        signingOutAccountIDs: Set<BrevAccount.ID>
    ) -> AccountsSectionActionPresentation {
        AccountsSectionActionPresentation(
            title: String(localized: "Remove", bundle: .module),
            isDisabled: isAddingAccount || !signingOutAccountIDs.isEmpty
        )
    }

    /// Removal-dialog copy. Lists linked PIM sources so the user sees what
    /// is removed with the account; the empty case keeps the historical
    /// single-line message (ADR-0072). Both end with what only this device has.
    static func removalMessage(
        linkedSources: [PIMSource],
        affectsOtherDevices: Bool = false,
        unsyncedChanges: AccountUnsyncedChanges = AccountUnsyncedChanges()
    ) -> String {
        guard !linkedSources.isEmpty else {
            return dialogMessage(
                String(
                    localized: "Brev removes this account from the local app. Server mail is not deleted.",
                    bundle: .module
                ),
                affectsOtherDevices: affectsOtherDevices,
                unsyncedChanges: unsyncedChanges
            )
        }
        let names = linkedSources.map(\.displayName).joined(separator: ", ")
        let message = String(
            localized: "Brev removes this account from the local app. Server mail is not deleted. Linked sources: \(names). They and their unsent drafts are removed too; provider data is never deleted.",
            bundle: .module
        )
        return dialogMessage(message, affectsOtherDevices: affectsOtherDevices, unsyncedChanges: unsyncedChanges)
    }

    /// Sign-out dialog copy. Signing out deletes the same local data as removing the account.
    static func signOutMessage(affectsOtherDevices: Bool = false, unsyncedChanges: AccountUnsyncedChanges) -> String {
        dialogMessage(
            String(
                localized: "You will need to sign in again to read this account's mail in Brev.",
                bundle: .module
            ),
            affectsOtherDevices: affectsOtherDevices,
            unsyncedChanges: unsyncedChanges
        )
    }

    /// Whether removing the account here can sign Brev out of it on other devices. Both dialogs revoke Brev's
    /// access at Google, and Google ends it for every Brev app the account is signed in to.
    static func affectsOtherDevices(_ account: BrevAccount, backend: (any MailBackend)?) -> Bool {
        // An account that is not running has no backend to ask. A native Gmail account is revoked anyway,
        // as long as its token is still stored.
        backend?.extendedCapabilities.contains(.revokesProviderAccessOnRemoval)
            ?? (account.backendIdentifier == BrevAccount.gmailAPIBackendIdentifier)
    }

    private static func dialogMessage(
        _ message: String,
        affectsOtherDevices: Bool,
        unsyncedChanges: AccountUnsyncedChanges
    ) -> String {
        guard affectsOtherDevices else { return unsyncedChanges.appended(to: message) }
        let notice = String(
            localized: "If you use Brev with this Google account on other devices, you may need to sign in again there.",
            bundle: .module
        )
        return unsyncedChanges.appended(to: "\(message) \(notice)")
    }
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

/// Asks before an account signs out and says what only this device has.
private struct AccountSignOutConfirmation: ViewModifier {
    @Binding var account: BrevAccount?
    let affectsOtherDevices: (BrevAccount) -> Bool
    let unsyncedChanges: AccountUnsyncedChanges
    let onConfirm: (BrevAccount) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            String(localized: "Sign out of this account?", bundle: .module),
            isPresented: Binding(get: { account != nil }, set: { if !$0 { account = nil } }),
            presenting: account
        ) { account in
            Button(String(localized: "Sign out of \(account.emailAddress)", bundle: .module), role: .destructive) {
                onConfirm(account)
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: { account in
            Text(AccountsSectionPresentation.signOutMessage(
                affectsOtherDevices: affectsOtherDevices(account),
                unsyncedChanges: unsyncedChanges
            ))
        }
    }
}

/// One checkmark row in the "Default mailbox" list of an account.
struct AccountDefaultMailboxChoice: Equatable {
    let mailboxID: String
    let title: String
    let isSelected: Bool
}

enum AccountMailboxSelectionPresentation {
    /// Enabled mailboxes of one account as a pick-one list; the default carries
    /// the checkmark. A disabled mailbox can never be the default, so it is absent.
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
                title: mailbox.displayName.isEmpty ? mailbox.email : mailbox.displayName,
                isSelected: row.isDefault
            )
        }
    }

    static func row(
        sourceID: MailSourceID,
        availableSourceIDs: [MailSourceID],
        preferences: MailboxSourcePreferences
    ) -> AccountMailboxRowPresentation {
        let enabledSourceIDs = MailboxSourcePreferencesPolicy.enabledSourceIDs(
            availableSourceIDs: availableSourceIDs,
            preferences: preferences
        )
        let isEnabled = enabledSourceIDs.contains(sourceID)
        let defaultSourceID = MailboxSourcePreferencesPolicy.defaultSourceID(
            availableSourceIDs: availableSourceIDs,
            preferences: preferences
        )
        let isDefault = defaultSourceID == sourceID

        return AccountMailboxRowPresentation(
            isEnabled: isEnabled,
            canToggle: !isEnabled || enabledSourceIDs.count > 1,
            isDefault: isDefault,
            defaultActionTitle: isDefault ? String(localized: "Default", bundle: .module) : String(
                localized: "Make default",
                bundle: .module
            ),
            isDefaultActionDisabled: !isEnabled || isDefault
        )
    }
}

struct AccountsSection: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let accounts: [BrevAccount]
    let currentAccountID: BrevAccount.ID?
    let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    let isAddAccountAvailable: Bool
    let onAddAccount: () async -> Void
    let onSetDefault: (BrevAccount) async -> Void
    let onSignOut: (BrevAccount) async -> Void
    /// Removes the account and its linked PIM sources; the second argument
    /// carries the user's explicit cache choice for those sources.
    let onRemoveAccount: (BrevAccount, Bool) async -> Void
    /// Lists PIM sources linked to an account so the removal dialog can
    /// name them instead of silently orphaning them (ADR-0072).
    let linkedSourcesProvider: @MainActor (BrevAccount.ID) async -> [PIMSource]
    /// Counts the offline changes that removing these sources would delete.
    let unsyncedChangeCountProvider: @MainActor ([PIMSource.ID]) async -> Int
    /// Invoked when the user chooses Sign in on a restored account row; the
    /// app wires this to the add-account flow prefilled with the entry's
    /// email/server settings where a prefill seam exists.
    let onSignInRestoredAccount: (AccountBackupEntry) -> Void

    private let settingsStore: SettingsPersistenceStore
    private let pendingRestoredStore: PendingRestoredAccountsStore
    @State private var pendingRestoredEntries: [AccountBackupEntry] = []
    @State private var fetchSettings: FetchScheduleSettings
    @State private var gmailInstantPushEnabled: Bool
    @State private var mailboxPreferences: MailboxSourcePreferences
    @State private var mailboxesByAccountID: [BrevAccount.ID: [Mailbox]] = [:]
    @State private var mailboxLoadErrorsByAccountID: [BrevAccount.ID: String] = [:]
    @State private var loadingMailboxAccountIDs: Set<BrevAccount.ID> = []
    @State private var isAddingAccount = false
    @State private var signingOutAccountIDs: Set<BrevAccount.ID> = []
    @State private var accountPendingRemoval: BrevAccount?
    @State private var accountPendingSignOut: BrevAccount?
    #if os(iOS)
    @State private var restoredEntryPendingRemoval: AccountBackupEntry?
    #endif
    /// Sources linked to `accountPendingRemoval`, loaded before the
    /// removal dialog opens so the dialog can name them.
    @State private var linkedSourcesForRemoval: [PIMSource] = []
    /// What the account in the open removal or sign-out dialog would lose.
    @State private var unsyncedChanges = AccountUnsyncedChanges()
    /// Per-account undismissed replay conflicts. Keyed by `BrevAccount.ID`.
    @State private var conflictsByAccountID: [BrevAccount.ID: [ReplayConflict]] = [:]
    /// The account whose conflict review sheet is currently open.
    @State private var conflictReviewAccountID: BrevAccount.ID?

    init(
        accounts: [BrevAccount],
        currentAccountID: BrevAccount.ID?,
        backendProvider: @MainActor @escaping (BrevAccount.ID) -> (any MailBackend)? = { _ in nil },
        isAddAccountAvailable: Bool = true,
        settingsStore: SettingsPersistenceStore = .standard,
        onAddAccount: @escaping () async -> Void,
        onSetDefault: @escaping (BrevAccount) async -> Void,
        onSignOut: @escaping (BrevAccount) async -> Void,
        onRemoveAccount: @escaping (BrevAccount, Bool) async -> Void,
        linkedSourcesProvider: @MainActor @escaping (BrevAccount.ID) async -> [PIMSource] = { _ in [] },
        unsyncedChangeCountProvider: @MainActor @escaping ([PIMSource.ID]) async -> Int = { _ in 0 },
        pendingRestoredStore: PendingRestoredAccountsStore = .init(),
        onSignInRestoredAccount: @escaping (AccountBackupEntry) -> Void = { _ in }
    ) {
        self.accounts = accounts
        self.currentAccountID = currentAccountID
        self.backendProvider = backendProvider
        self.isAddAccountAvailable = isAddAccountAvailable
        self.settingsStore = settingsStore
        self.onAddAccount = onAddAccount
        self.onSetDefault = onSetDefault
        self.onSignOut = onSignOut
        self.onRemoveAccount = onRemoveAccount
        self.linkedSourcesProvider = linkedSourcesProvider
        self.unsyncedChangeCountProvider = unsyncedChangeCountProvider
        self.pendingRestoredStore = pendingRestoredStore
        self.onSignInRestoredAccount = onSignInRestoredAccount
        _fetchSettings = State(initialValue: settingsStore.fetchScheduleSettings())
        _gmailInstantPushEnabled = State(
            initialValue: GmailInstantPushPreference.isEnabled(in: settingsStore.defaults)
        )
        _mailboxPreferences = State(initialValue: settingsStore.mailboxSourcePreferences())
    }

    var body: some View {
        SectionScaffold(title: String(localized: "Accounts", bundle: .module)) {
            SettingsGroupStack {
                accountListGroup
                restoredAccountsGroup
                fetchScheduleGroup
            }
        }
        .confirmationDialog(
            String(localized: "Remove account?", bundle: .module),
            isPresented: removeConfirmationBinding,
            presenting: accountPendingRemoval
        ) { account in
            if linkedSourcesForRemoval.isEmpty {
                Button(String(localized: "Remove \(account.emailAddress)", bundle: .module), role: .destructive) {
                    startRemove(account, deleteLinkedSourceCache: false)
                }
            } else {
                Button(String(localized: "Remove, keep cached copies", bundle: .module)) {
                    startRemove(account, deleteLinkedSourceCache: false)
                }
                Button(String(localized: "Remove and delete cached data", bundle: .module), role: .destructive) {
                    startRemove(account, deleteLinkedSourceCache: true)
                }
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: { account in
            // No accessibility label: VoiceOver must read what will be lost.
            Text(AccountsSectionPresentation.removalMessage(
                linkedSources: linkedSourcesForRemoval,
                affectsOtherDevices: affectsOtherDevices(account),
                unsyncedChanges: unsyncedChanges
            ))
        }
        #if os(macOS)
        .modifier(signOutConfirmation)
        #endif
        #if os(iOS)
        .confirmationDialog(
            String(localized: "Remove restored account?", bundle: .module),
            isPresented: restoredRemovalBinding,
            presenting: restoredEntryPendingRemoval
        ) { entry in
            Button(String(localized: "Remove \(entry.account.emailAddress)", bundle: .module), role: .destructive) {
                pendingRestoredStore.remove(accountID: entry.account.id)
                reloadPendingRestoredAccounts()
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: { _ in
            Text("Brev forgets this restored account. You can add it again later.", bundle: .module)
        }
        #endif
        .sheet(item: conflictReviewBinding) { account in
            ConflictReviewSheet(
                conflicts: conflictListBinding(for: account.id),
                onDismissConflict: { conflict in
                    await dismissConflict(conflict, account: account)
                },
                onDismissAll: {
                    await dismissAllConflicts(account: account)
                },
                onRetryConflict: { conflict in
                    await retryConflict(conflict, account: account)
                },
                onRetryAll: {
                    await retrySync(account: account)
                }
            )
        }
        .task(id: mailboxLoadTaskID) {
            await loadMailboxesForAccounts()
        }
        .task { reloadPendingRestoredAccounts() }
        // Dedicated store notification — a blanket UserDefaults observer
        // would re-decode the pending list on every unrelated defaults write.
        .onReceive(
            NotificationCenter.default.publisher(for: .brevPendingRestoredAccountsDidChange)
        ) { _ in
            reloadPendingRestoredAccounts()
        }
    }

    // MARK: - Sub-views

    @ViewBuilder
    private var accountListGroup: some View {
        let title = String(localized: "Signed-in accounts", bundle: .module)
        #if os(iOS)
        SettingsGroup(title: title, subtitle: "", symbolName: "person.crop.circle") {
            addAccountButton
            accountRows
        }
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            HStack(spacing: BrevSpacing.md) {
                Text(verbatim: title)
                    .id(title)
                    .brevFont(.headline, desktopSize: SettingsLayout.groupTitleSize)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                addAccountButton
            }
            accountRows.settingsGroupedSurface()
        }
        #endif
    }

    @ViewBuilder
    private var addAccountButton: some View {
        if AccountsSectionPresentation.showsAddAccountAction(isAddAccountAvailable: isAddAccountAvailable) {
            #if os(iOS)
            Button {
                startAddAccount()
            } label: {
                Label(addAccountPresentation.title, systemImage: "plus.circle.fill")
            }
            .foregroundStyle((addAccountPresentation.isDisabled ? theme.textSecondary : theme.semanticAccent).color)
            .disabled(addAccountPresentation.isDisabled)
            #else
            SettingsButton(addAccountPresentation.title, systemImage: SettingsButton.addSymbol, style: .primary) {
                startAddAccount()
            }
            .disabled(addAccountPresentation.isDisabled)
            #endif
        }
    }

    private var accountRows: some View {
        SettingsRowStack {
            if accounts.isEmpty {
                Text("No accounts signed in.", bundle: .module)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
            } else {
                #if os(iOS)
                ForEach(accounts) { account in
                    NavigationLink {
                        accountDetail(account)
                    } label: {
                        accountSummaryRow(account)
                    }
                }
                #else
                SettingsRowStack(spacing: BrevSpacing.sm) {
                    ForEach(accounts) { account in
                        if account.id != accounts.first?.id {
                            BrevDivider()
                        }
                        AccountRow(
                            account: account,
                            isCurrent: account.id == currentAccountID,
                            mailboxes: mailboxesByAccountID[account.id] ?? [],
                            availableSourceIDs: availableSourceIDs,
                            mailboxPreferences: mailboxPreferences,
                            isLoadingMailboxes: loadingMailboxAccountIDs.contains(account.id),
                            mailboxLoadError: mailboxLoadErrorsByAccountID[account.id],
                            replayConflictCount: conflictsByAccountID[account.id]?.count ?? 0,
                            setDefaultPresentation: setDefaultPresentation(for: account),
                            signOutPresentation: signOutPresentation(for: account),
                            removePresentation: removePresentation,
                            onSetDefault: { startSetDefault(account) },
                            onSignOut: { prepareSignOut(account) },
                            onRemove: { prepareRemoval(account) },
                            onReviewConflicts: { conflictReviewAccountID = account.id },
                            onToggleMailbox: { mailbox, isEnabled in
                                setMailbox(mailbox, for: account, isEnabled: isEnabled)
                            },
                            onSetDefaultMailbox: { mailbox in
                                setDefaultMailbox(mailbox, for: account)
                            }
                        )
                    }
                }
                #endif
            }
        }
    }

    /// Accounts parked by a backup restore until the user signs in again
    /// (ADR-0076 decision 5). Entries whose email is already signed in are
    /// hidden — restore drops them, and a later manual sign-in removes the
    /// row without touching the store.
    @ViewBuilder
    private var restoredAccountsGroup: some View {
        let visibleEntries = pendingRestoredEntries.filter { entry in
            !accounts.contains {
                $0.emailAddress.caseInsensitiveCompare(entry.account.emailAddress) == .orderedSame
            }
        }
        if !visibleEntries.isEmpty {
            SettingsGroup(
                title: String(localized: "Restored accounts — sign in to finish", bundle: .module),
                subtitle: String(
                    localized: "Backups never include passwords. Sign in to reconnect each account.",
                    bundle: .module
                ),
                symbolName: "person.badge.clock"
            ) {
                #if os(iOS)
                ForEach(visibleEntries) { entry in
                    restoredAccountRows(entry)
                }
                #else
                SettingsRowStack(spacing: BrevSpacing.xs) {
                    ForEach(visibleEntries) { entry in
                        restoredAccountRow(entry)
                    }
                }
                #endif
            }
        }
    }

    private func restoredAccountRow(_ entry: AccountBackupEntry) -> some View {
        HStack(spacing: BrevSpacing.md) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(entry.account.displayName.isEmpty
                    ? entry.account.emailAddress
                    : entry.account.displayName)
                    .brevFont(.body)
                Text(entry.account.emailAddress)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                Text(entry.account.backendDisplayName)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer()
            SettingsButton(String(localized: "Sign in", bundle: .module)) {
                onSignInRestoredAccount(entry)
            }
            SettingsButton(String(localized: "Remove", bundle: .module), style: .destructive) {
                pendingRestoredStore.remove(accountID: entry.account.id)
                reloadPendingRestoredAccounts()
            }
        }
        .padding(.vertical, BrevSpacing.xxs)
    }

    #if os(iOS)
    /// Restored accounts as plain rows: identity, then Sign in and a confirmed Remove.
    @ViewBuilder
    private func restoredAccountRows(_ entry: AccountBackupEntry) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(entry.account.displayName.isEmpty ? entry.account.emailAddress : entry.account.displayName)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
            Text(entry.account.emailAddress)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
        }
        .accessibilityElement(children: .combine)
        Button(String(localized: "Sign in", bundle: .module)) {
            onSignInRestoredAccount(entry)
        }
        .foregroundStyle(theme.accent.color)
        Button(String(localized: "Remove", bundle: .module), role: .destructive) {
            restoredEntryPendingRemoval = entry
        }
    }

    /// Summary row in the account list: name first, address beneath, a plain
    /// "Default" tag instead of a chip.
    @ViewBuilder
    private func accountSummaryRow(_ account: BrevAccount) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            // At accessibility sizes the avatar and the trailing tag would
            // squeeze the address into a column, so everything stacks.
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                accountSummaryText(account)
                if account.id == currentAccountID {
                    Text("Default", bundle: .module)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .accessibilityElement(children: .combine)
        } else {
            HStack(spacing: BrevSpacing.md) {
                SettingsAccountBadge(account: account, diameter: 40)
                    .accessibilityHidden(true)
                accountSummaryText(account)
                Spacer(minLength: BrevSpacing.sm)
                if account.id == currentAccountID {
                    Text("Default", bundle: .module)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func accountSummaryText(_ account: BrevAccount) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(AccountsSectionPresentation.title(for: account))
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
            Text(account.emailAddress)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    /// One account's page: identity, per-mailbox switches, a checkmark list for
    /// the default mailbox, then sign out and remove (both confirmed).
    private func accountDetail(_ account: BrevAccount) -> some View {
        let mailboxes = mailboxesByAccountID[account.id] ?? []
        let isCurrent = account.id == currentAccountID
        return Form {
            Section {
                accountSummaryRow(account)
                LabeledContent {
                    Text(account.backendDisplayName).foregroundStyle(theme.textSecondary.color)
                } label: {
                    Text("Account type", bundle: .module).foregroundStyle(theme.textPrimary.color)
                }
                .brevFont(.body)
                if !isCurrent {
                    let presentation = setDefaultPresentation(for: account)
                    Button(String(localized: "Make default account", bundle: .module)) {
                        startSetDefault(account)
                    }
                    .foregroundStyle((presentation.isDisabled ? theme.textSecondary : theme.accent).color)
                    .disabled(presentation.isDisabled)
                }
            }
            .listRowBackground(theme.bgPrimary.color)

            if let conflictTitle = ConflictReviewPresentation.reviewButtonTitle(
                conflictCount: conflictsByAccountID[account.id]?.count ?? 0
            ) {
                Section {
                    Button {
                        conflictReviewAccountID = account.id
                    } label: {
                        Label(conflictTitle, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(theme.warning.color)
                    }
                    .accessibilityHint(String(localized: "Opens the list of sync conflicts.", bundle: .module))
                }
                .listRowBackground(theme.bgPrimary.color)
            }

            mailboxSections(for: account, mailboxes: mailboxes)

            Section {
                let signOut = signOutPresentation(for: account)
                Button(signOut.title) { prepareSignOut(account) }
                    .foregroundStyle((signOut.isDisabled ? theme.textSecondary : theme.accent).color)
                    .disabled(signOut.isDisabled)
                let remove = removePresentation
                Button(remove.title, role: .destructive) { prepareRemoval(account) }
                    .disabled(remove.isDisabled)
            }
            .listRowBackground(theme.bgPrimary.color)
        }
        .settingsFormChrome()
        .navigationTitle(AccountsSectionPresentation.title(for: account))
        .navigationBarTitleDisplayMode(.inline)
        .dismissesWhen(absent: accounts.contains { $0.id == account.id })
        .modifier(signOutConfirmation)
    }

    @ViewBuilder
    private func mailboxSections(for account: BrevAccount, mailboxes: [Mailbox]) -> some View {
        let isLoading = loadingMailboxAccountIDs.contains(account.id)
        let loadError = mailboxLoadErrorsByAccountID[account.id]
        if AccountsSectionPresentation.showsMailboxControls(
            mailboxCount: mailboxes.count,
            isLoading: isLoading,
            hasError: loadError != nil
        ) {
            if isLoading {
                Section {
                    HStack(spacing: BrevSpacing.sm) {
                        ProgressView().tint(theme.accent.color)
                        Text("Loading mailboxes…", bundle: .module)
                            .brevFont(.body)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                .listRowBackground(theme.bgPrimary.color)
            } else if let loadError {
                Section {
                    Label(loadError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(theme.textSecondary.color)
                }
                .listRowBackground(theme.bgPrimary.color)
            } else {
                Section {
                    ForEach(mailboxes) { mailbox in
                        let presentation = AccountMailboxSelectionPresentation.row(
                            sourceID: sourceID(for: mailbox, account: account),
                            availableSourceIDs: availableSourceIDs,
                            preferences: mailboxPreferences
                        )
                        let title = mailbox.displayName.isEmpty ? mailbox.email : mailbox.displayName
                        Toggle(isOn: Binding(
                            get: { presentation.isEnabled },
                            set: { setMailbox(mailbox, for: account, isEnabled: $0) }
                        )) {
                            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                                Text(title)
                                    .brevFont(.body)
                                    .foregroundStyle(theme.textPrimary.color)
                                if !mailbox.displayName.isEmpty {
                                    Text(mailbox.email)
                                        .brevFont(.footnote)
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                            }
                        }
                        .tint(theme.accent.color)
                        .disabled(!presentation.canToggle)
                        .accessibilityLabel(String(localized: "Show \(title) in Mail", bundle: .module))
                    }
                } header: {
                    Text("Show in Mail", bundle: .module)
                        .textCase(nil)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                } footer: {
                    Text("Choose which mailboxes appear in Mail. At least one stays on.", bundle: .module)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .listRowBackground(theme.bgPrimary.color)

                let choices = AccountMailboxSelectionPresentation.defaultChoices(
                    accountID: account.id,
                    mailboxes: mailboxes,
                    availableSourceIDs: availableSourceIDs,
                    preferences: mailboxPreferences
                )
                Section {
                    ForEach(choices, id: \.mailboxID) { choice in
                        Button {
                            if let mailbox = mailboxes.first(where: { $0.id == choice.mailboxID }) {
                                setDefaultMailbox(mailbox, for: account)
                            }
                        } label: {
                            HStack {
                                Text(choice.title)
                                    .brevFont(.body)
                                    .foregroundStyle(theme.textPrimary.color)
                                Spacer(minLength: BrevSpacing.sm)
                                if choice.isSelected {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(theme.accent.color)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(choice.isSelected ? .isSelected : [])
                    }
                } header: {
                    Text("Default mailbox", bundle: .module)
                        .textCase(nil)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                } footer: {
                    Text("Brev opens the default mailbox first.", bundle: .module)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .listRowBackground(theme.bgPrimary.color)
            }
        }
    }

    private var restoredRemovalBinding: Binding<Bool> {
        Binding(
            get: { restoredEntryPendingRemoval != nil },
            set: { if !$0 { restoredEntryPendingRemoval = nil } }
        )
    }
    #endif

    private func reloadPendingRestoredAccounts() {
        pendingRestoredEntries = pendingRestoredStore.entries()
    }

    private var hasNativeGmailAccount: Bool {
        accounts.contains { $0.backendIdentifier == BrevAccount.gmailAPIBackendIdentifier }
    }

    private var fetchScheduleGroup: some View {
        SettingsGroup(
            title: String(localized: "Fetch schedule", bundle: .module),
            subtitle: String(localized: "Applies to all accounts. Choose how often Brev checks for new mail.", bundle: .module),
            symbolName: "envelope.arrow.triangle.branch"
        ) {
            SettingsRowStack {
                SettingsPickerRow(
                    symbolName: "clock",
                    title: String(localized: "Check for mail", bundle: .module),
                    subtitle: FetchSchedulePresentation.intervalSubtitle(fetchSettings.interval),
                    selection: fetchIntervalBinding
                ) {
                    ForEach(FetchInterval.allCases) { interval in
                        Text(interval.title).tag(interval)
                    }
                }

                if hasNativeGmailAccount {
                    SettingsToggleRow(
                        symbolName: "bolt.horizontal.circle",
                        title: String(localized: "Instant Gmail push (IMAP IDLE)", bundle: .module),
                        subtitle: String(
                            localized: "Opens a direct read-only IDLE connection to imap.gmail.com using your Google sign-in for ~1–2 second delivery instead of 20-second API checks.",
                            bundle: .module
                        ),
                        isOn: gmailInstantPushBinding,
                        isEnabled: fetchSettings.interval == .automatic
                    )
                }
            }
        }
    }

    private var gmailInstantPushBinding: Binding<Bool> {
        Binding(
            get: { gmailInstantPushEnabled },
            set: { newValue in
                gmailInstantPushEnabled = newValue
                GmailInstantPushPreference.setEnabled(newValue, in: settingsStore.defaults)
            }
        )
    }

    private var fetchIntervalBinding: Binding<FetchInterval> {
        Binding(
            get: { fetchSettings.interval },
            set: { newValue in
                fetchSettings.interval = newValue
                settingsStore.save(fetchSettings)
            }
        )
    }

    // MARK: - Presentation

    private var addAccountPresentation: AccountsSectionActionPresentation {
        AccountsSectionPresentation.addAccountAction(
            isAddingAccount: isAddingAccount,
            signingOutAccountIDs: signingOutAccountIDs
        )
    }

    private func signOutPresentation(for account: BrevAccount) -> AccountsSectionActionPresentation {
        AccountsSectionPresentation.signOutAction(
            accountID: account.id,
            isAddingAccount: isAddingAccount,
            signingOutAccountIDs: signingOutAccountIDs
        )
    }

    private func setDefaultPresentation(for account: BrevAccount) -> AccountsSectionActionPresentation {
        AccountsSectionPresentation.setDefaultAction(
            accountID: account.id,
            currentAccountID: currentAccountID,
            isAddingAccount: isAddingAccount,
            signingOutAccountIDs: signingOutAccountIDs
        )
    }

    private var removePresentation: AccountsSectionActionPresentation {
        AccountsSectionPresentation.removeAction(
            isAddingAccount: isAddingAccount,
            signingOutAccountIDs: signingOutAccountIDs
        )
    }

    private var signOutConfirmation: AccountSignOutConfirmation {
        AccountSignOutConfirmation(
            account: $accountPendingSignOut,
            affectsOtherDevices: affectsOtherDevices,
            unsyncedChanges: unsyncedChanges,
            onConfirm: startSignOut
        )
    }

    private func affectsOtherDevices(_ account: BrevAccount) -> Bool {
        AccountsSectionPresentation.affectsOtherDevices(account, backend: backendProvider(account.id))
    }

    private var removeConfirmationBinding: Binding<Bool> {
        Binding(
            get: { accountPendingRemoval != nil },
            set: { isPresented in
                if !isPresented {
                    accountPendingRemoval = nil
                    linkedSourcesForRemoval = []
                }
            }
        )
    }

    private var mailboxLoadTaskID: String {
        accounts.map(\.id).sorted().joined(separator: "|")
    }

    private var availableSourceIDs: [MailSourceID] {
        accounts.flatMap { account in
            (mailboxesByAccountID[account.id] ?? []).map { mailbox in
                sourceID(for: mailbox, account: account)
            }
        }
    }

    private func startAddAccount() {
        guard !addAccountPresentation.isDisabled else { return }
        isAddingAccount = true
        Task { @MainActor in
            defer { isAddingAccount = false }
            await onAddAccount()
        }
    }

    private func startSetDefault(_ account: BrevAccount) {
        let presentation = setDefaultPresentation(for: account)
        guard !presentation.isDisabled else { return }
        Task { @MainActor in
            await onSetDefault(account)
        }
    }

    private func startSignOut(_ account: BrevAccount) {
        let presentation = signOutPresentation(for: account)
        guard !presentation.isDisabled else { return }
        signingOutAccountIDs.insert(account.id)
        Task { @MainActor in
            defer { signingOutAccountIDs.remove(account.id) }
            await onSignOut(account)
        }
    }

    /// Loads the account's linked PIM sources, then opens the removal
    /// dialog so it can name them and offer the cache choice (ADR-0072).
    private func prepareRemoval(_ account: BrevAccount) {
        Task { @MainActor in
            linkedSourcesForRemoval = await linkedSourcesProvider(account.id)
            unsyncedChanges = await loadUnsyncedChanges(of: account, linkedSources: linkedSourcesForRemoval)
            accountPendingRemoval = account
        }
    }

    /// Counts what only this device has, then asks before signing out.
    private func prepareSignOut(_ account: BrevAccount) {
        Task { @MainActor in
            let linkedSources = await linkedSourcesProvider(account.id)
            unsyncedChanges = await loadUnsyncedChanges(of: account, linkedSources: linkedSources)
            accountPendingSignOut = account
        }
    }

    private func loadUnsyncedChanges(of account: BrevAccount, linkedSources: [PIMSource]) async -> AccountUnsyncedChanges {
        await AccountUnsyncedChanges.load(
            backend: backendProvider(account.id), linkedSources: linkedSources, linkedSourceCount: unsyncedChangeCountProvider
        )
    }

    private func startRemove(_ account: BrevAccount, deleteLinkedSourceCache: Bool) {
        let presentation = removePresentation
        guard !presentation.isDisabled else { return }
        signingOutAccountIDs.insert(account.id)
        Task { @MainActor in
            defer { signingOutAccountIDs.remove(account.id) }
            await onRemoveAccount(account, deleteLinkedSourceCache)
        }
    }

    private func loadMailboxesForAccounts() async {
        for account in accounts {
            guard let backend = backendProvider(account.id) else { continue }
            loadingMailboxAccountIDs.insert(account.id)
            do {
                let mailboxes = try await backend.mailboxes()
                mailboxesByAccountID[account.id] = mailboxes
                mailboxLoadErrorsByAccountID[account.id] = nil
            } catch {
                mailboxLoadErrorsByAccountID[account.id] = error.localizedDescription
            }
            loadingMailboxAccountIDs.remove(account.id)

            // Load conflicts from SyncConflictManaging if the backend supports it.
            await loadConflicts(for: account)
        }
    }

    private func loadConflicts(for account: BrevAccount) async {
        guard let backend = backendProvider(account.id),
              let manager = backend.extensionService(SyncConflictManaging.self)
        else { return }
        let mailboxes = mailboxesByAccountID[account.id] ?? []
        let primaryMailbox = mailboxes.first(where: \.isPrimary) ?? mailboxes.first
        guard let primaryMailbox else { return }
        let sid = MailSourceID(accountID: account.id, mailboxID: primaryMailbox.id)
        let conflicts = await manager.replayConflicts(for: sid)
        conflictsByAccountID[account.id] = conflicts
    }

    private func dismissConflict(_ conflict: ReplayConflict, account: BrevAccount) async {
        guard let backend = backendProvider(account.id),
              let manager = backend.extensionService(SyncConflictManaging.self)
        else { return }
        let mailboxes = mailboxesByAccountID[account.id] ?? []
        let primaryMailbox = mailboxes.first(where: \.isPrimary) ?? mailboxes.first
        guard let primaryMailbox else { return }
        let sid = MailSourceID(accountID: account.id, mailboxID: primaryMailbox.id)
        await manager.dismissConflict(id: conflict.id, sourceID: sid)
        await loadConflicts(for: account)
    }

    private func dismissAllConflicts(account: BrevAccount) async {
        guard let backend = backendProvider(account.id),
              let manager = backend.extensionService(SyncConflictManaging.self)
        else { return }
        let mailboxes = mailboxesByAccountID[account.id] ?? []
        let primaryMailbox = mailboxes.first(where: \.isPrimary) ?? mailboxes.first
        guard let primaryMailbox else { return }
        let sid = MailSourceID(accountID: account.id, mailboxID: primaryMailbox.id)
        await manager.dismissAllConflicts(for: sid)
        await loadConflicts(for: account)
    }

    private func retryConflict(_ conflict: ReplayConflict, account: BrevAccount) async {
        guard let backend = backendProvider(account.id),
              let repairer = backend.extensionService(SyncHealthRepairing.self)
        else { return }
        let mailboxes = mailboxesByAccountID[account.id] ?? []
        let primaryMailbox = mailboxes.first(where: \.isPrimary) ?? mailboxes.first
        guard let primaryMailbox else { return }
        let sid = MailSourceID(accountID: account.id, mailboxID: primaryMailbox.id)
        // A changed draft may no longer be eligible. Only the backend can confirm removal.
        do {
            try await repairer.retryConflict(id: conflict.id, sourceID: sid)
            await loadConflicts(for: account)
        } catch { return }
    }

    private func retrySync(account: BrevAccount) async {
        guard let backend = backendProvider(account.id),
              let repairer = backend.extensionService(SyncHealthRepairing.self)
        else { return }
        let mailboxes = mailboxesByAccountID[account.id] ?? []
        let primaryMailbox = mailboxes.first(where: \.isPrimary) ?? mailboxes.first
        guard let primaryMailbox else { return }
        let sid = MailSourceID(accountID: account.id, mailboxID: primaryMailbox.id)
        try? await repairer.retrySync(for: sid)
        await loadConflicts(for: account)
    }

    /// Binding used by the `.sheet(item:)` modifier. Maps `conflictReviewAccountID`
    /// to the matching `BrevAccount` so the sheet receives a full account value.
    private var conflictReviewBinding: Binding<BrevAccount?> {
        Binding(
            get: {
                guard let id = conflictReviewAccountID else { return nil }
                return accounts.first { $0.id == id }
            },
            set: { account in
                conflictReviewAccountID = account?.id
            }
        )
    }

    /// Binding for the live conflict list used inside `ConflictReviewSheet`.
    private func conflictListBinding(for accountID: BrevAccount.ID) -> Binding<[ReplayConflict]> {
        Binding(
            get: { conflictsByAccountID[accountID] ?? [] },
            set: { conflictsByAccountID[accountID] = $0 }
        )
    }

    private func setMailbox(_ mailbox: Mailbox, for account: BrevAccount, isEnabled: Bool) {
        let sourceID = sourceID(for: mailbox, account: account)
        let available = availableSourceIDs
        var enabledSourceIDs = MailboxSourcePreferencesPolicy.enabledSourceIDs(
            availableSourceIDs: available,
            preferences: mailboxPreferences
        )

        if isEnabled {
            if !enabledSourceIDs.contains(sourceID) {
                enabledSourceIDs.append(sourceID)
            }
        } else {
            guard enabledSourceIDs.count > 1 else { return }
            enabledSourceIDs.removeAll { $0 == sourceID }
        }

        let proposedDefault = mailboxPreferences.defaultSourceID == sourceID && !isEnabled
            ? nil
            : mailboxPreferences.defaultSourceID
        mailboxPreferences = MailboxSourcePreferencesPolicy.normalized(
            availableSourceIDs: available,
            enabledSourceIDs: enabledSourceIDs,
            defaultSourceID: proposedDefault,
            preferredDefaultSourceID: preferredDefaultSourceID()
        )
        settingsStore.save(mailboxPreferences)
    }

    private func setDefaultMailbox(_ mailbox: Mailbox, for account: BrevAccount) {
        let sourceID = sourceID(for: mailbox, account: account)
        let available = availableSourceIDs
        var enabledSourceIDs = MailboxSourcePreferencesPolicy.enabledSourceIDs(
            availableSourceIDs: available,
            preferences: mailboxPreferences
        )
        if !enabledSourceIDs.contains(sourceID) {
            enabledSourceIDs.append(sourceID)
        }
        mailboxPreferences = MailboxSourcePreferencesPolicy.normalized(
            availableSourceIDs: available,
            enabledSourceIDs: enabledSourceIDs,
            defaultSourceID: sourceID,
            preferredDefaultSourceID: preferredDefaultSourceID()
        )
        settingsStore.save(mailboxPreferences)

        Task {
            try? await backendProvider(account.id)?.switchMailbox(id: mailbox.id)
        }
    }

    private func preferredDefaultSourceID() -> MailSourceID? {
        for account in accounts {
            guard let mailboxes = mailboxesByAccountID[account.id] else { continue }
            if let primary = mailboxes.first(where: \.isPrimary) {
                return sourceID(for: primary, account: account)
            }
        }
        return availableSourceIDs.first
    }

    private func sourceID(for mailbox: Mailbox, account: BrevAccount) -> MailSourceID {
        MailSourceID(accountID: account.id, mailboxID: mailbox.id)
    }
}

struct AccountRow: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.settingsAccountSources) private var orderedSourceIDs
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    let account: BrevAccount
    let isCurrent: Bool
    let mailboxes: [Mailbox]
    let availableSourceIDs: [MailSourceID]
    let mailboxPreferences: MailboxSourcePreferences
    let isLoadingMailboxes: Bool
    let mailboxLoadError: String?
    /// Number of undismissed replay conflicts for this account.
    let replayConflictCount: Int
    let setDefaultPresentation: AccountsSectionActionPresentation
    let signOutPresentation: AccountsSectionActionPresentation
    let removePresentation: AccountsSectionActionPresentation
    let onSetDefault: () -> Void
    let onSignOut: () -> Void
    let onRemove: () -> Void
    /// Called when the user taps "Review N conflicts".
    let onReviewConflicts: () -> Void
    let onToggleMailbox: (Mailbox, Bool) -> Void
    let onSetDefaultMailbox: (Mailbox) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Group {
                switch layoutKind {
                case .horizontal:
                    horizontalLayout
                case .compact:
                    compactLayout
                }
            }

            if let conflictButtonTitle = ConflictReviewPresentation.reviewButtonTitle(
                conflictCount: replayConflictCount
            ) {
                conflictBanner(title: conflictButtonTitle)
            }

            if shouldShowMailboxControls {
                mailboxControls
                    .padding(.leading, Self.badgeDiameter + BrevSpacing.md)
            }
        }
    }

    private static let badgeDiameter: CGFloat = 36

    private func conflictBanner(title: String) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(theme.warning.color)
                .frame(width: 18)
            Text(title)
                .brevFont(.caption)
                .foregroundStyle(theme.warning.color)
            Spacer(minLength: BrevSpacing.sm)
            SettingsButton(String(localized: "Review…", bundle: .module)) {
                onReviewConflicts()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "\(title). Tap to review.", bundle: .module))
    }

    private var layoutKind: AccountRowLayoutKind {
        #if os(iOS)
        AccountRowLayoutPolicy.layout(
            for: horizontalSizeClass,
            platform: .iOS
        )
        #else
        AccountRowLayoutPolicy.layout(
            for: nil,
            platform: .macOS
        )
        #endif
    }

    private var horizontalLayout: some View {
        HStack(spacing: BrevSpacing.md) {
            avatar
            accountIdentity(emailLineLimit: 1)
                .layoutPriority(1)

            Spacer()

            backendBadge

            compactActionsMenu
        }
        .padding(.vertical, BrevSpacing.xs)
    }

    private var compactLayout: some View {
        HStack(alignment: .top, spacing: BrevSpacing.md) {
            avatar
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                accountIdentity(emailLineLimit: 2)
                HStack(spacing: BrevSpacing.xs) {
                    backendBadge
                    if isCurrent {
                        defaultBadge
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            compactActionsMenu
        }
    }

    private var avatar: some View {
        SettingsAccountBadge(account: account, diameter: Self.badgeDiameter)
    }

    private func accountIdentity(emailLineLimit: Int) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            HStack(spacing: BrevSpacing.xs) {
                Text(AccountsSectionPresentation.title(for: account))
                    .brevFont(.headline, desktopSize: 16)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if isCurrent, layoutKind == .horizontal {
                    defaultBadge
                }
            }
            if AccountsSectionPresentation.title(for: account) != account.emailAddress {
                Text(account.emailAddress)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(emailLineLimit)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var backendBadge: some View {
        Text(account.backendDisplayName)
            .brevFont(.body)
            .foregroundStyle(theme.textSecondary.color)
            .lineLimit(1)
            .accessibilityLabel(String(localized: "Account type: \(account.backendDisplayName)", bundle: .module))
    }

    private var defaultBadge: some View {
        Text("Default account", bundle: .module)
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)
            .lineLimit(1)
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.vertical, BrevSpacing.xxs)
            .background(Capsule().fill(theme.bgTertiary.color))
    }

    private var compactActionsMenu: some View {
        Menu {
            if !isCurrent {
                Button(setDefaultPresentation.title) { onSetDefault() }
                    .disabled(setDefaultPresentation.isDisabled)
            }

            Button(signOutPresentation.title) {
                onSignOut()
            }
            .disabled(signOutPresentation.isDisabled)

            Button(removePresentation.title, role: .destructive) {
                onRemove()
            }
            .disabled(removePresentation.isDisabled)
        } label: {
            Image(systemName: "ellipsis.circle")
                .symbolRenderingMode(.hierarchical)
            #if os(iOS)
                .foregroundStyle(theme.accent.color)
                .frame(minWidth: 44, minHeight: 44)
            #else
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: 24, height: 24)
            #endif
                .contentShape(Rectangle())
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        #endif
        .accessibilityLabel(String(localized: "Account actions for \(account.emailAddress)", bundle: .module))
    }

    private var shouldShowMailboxControls: Bool {
        isLoadingMailboxes || mailboxLoadError != nil || mailboxes.count > 1
    }

    @ViewBuilder
    private var mailboxControls: some View {
        if isLoadingMailboxes {
            HStack(spacing: BrevSpacing.sm) {
                ProgressView()
                    .controlSize(.small)
                    .tint(theme.accent.color)
                Text("Loading mailboxes…", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        } else if let mailboxLoadError {
            HStack(alignment: .top, spacing: BrevSpacing.sm) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(theme.warning.color)
                Text(mailboxLoadError)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                Text("Mailboxes", bundle: .module)
                    .brevFont(.headline, desktopSize: 13)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityAddTraits(.isHeader)
                SettingsList(mailboxes) { mailbox in
                    mailboxRow(mailbox)
                }
            }
        }
    }

    private func mailboxRow(_ mailbox: Mailbox) -> some View {
        let sourceID = MailSourceID(accountID: account.id, mailboxID: mailbox.id)
        let presentation = AccountMailboxSelectionPresentation.row(
            sourceID: sourceID,
            availableSourceIDs: availableSourceIDs,
            preferences: mailboxPreferences
        )

        // The switch is a separate trailing control rather than the toggle's
        // own label. A macOS switch hugs its label, so with the name inside
        // the `Toggle` it landed mid-row against the text instead of lining
        // up with the other trailing controls.
        return Group {
            if layoutKind == .compact {
                // Compact: name/email get the full row width, and the
                // toggle + default controls sit on their own line below.
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    mailboxIdentity(mailbox)
                    HStack(spacing: BrevSpacing.sm) {
                        mailboxToggle(presentation: presentation, mailbox: mailbox)
                        mailboxDefaultControl(presentation: presentation, mailbox: mailbox)
                            .frame(height: 28, alignment: .leading)
                        Spacer(minLength: 0)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: BrevSpacing.sm) {
                    mailboxIdentity(mailbox)

                    Spacer(minLength: BrevSpacing.sm)

                    mailboxDefaultControl(presentation: presentation, mailbox: mailbox)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 122, minHeight: 28, alignment: mailboxDefaultAlignment)
                    mailboxToggle(presentation: presentation, mailbox: mailbox)
                }
            }
        }
    }

    private func mailboxIdentity(_ mailbox: Mailbox) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
            // The sidebar lists each of these mailboxes as its own account.
            if let category = MailIdentityColorPolicy.sourceCategory(
                sourceID: MailSourceID(accountID: account.id, mailboxID: mailbox.id),
                orderedSourceIDs: orderedSourceIDs
            ) {
                Circle()
                    .fill(theme.categoryColor(category).color)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(mailbox.displayName.isEmpty ? mailbox.email : mailbox.displayName)
                    .brevFont(.subheadline, desktopSize: 14)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !mailbox.displayName.isEmpty, mailbox.displayName != mailbox.email {
                    Text(mailbox.email)
                        .brevFont(.callout, desktopSize: 13)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    private func mailboxToggle(
        presentation: AccountMailboxRowPresentation,
        mailbox: Mailbox
    ) -> some View {
        SettingsSwitch(
            label: String(localized: "Enable mailbox \(mailbox.email)", bundle: .module),
            isOn: Binding(
                get: { presentation.isEnabled },
                set: { onToggleMailbox(mailbox, $0) }
            )
        )
        .disabled(!presentation.canToggle)
    }

    private var mailboxDefaultAlignment: Alignment {
        #if os(macOS)
        .trailing
        #else
        .leading
        #endif
    }

    private func mailboxDefaultControl(
        presentation: AccountMailboxRowPresentation,
        mailbox: Mailbox
    ) -> some View {
        // Every row lays out both and shows one, so the column is as wide as
        // the wider of the two in any language and the switches line up.
        ZStack(alignment: mailboxDefaultAlignment) {
            Label(String(localized: "Default mailbox", bundle: .module), systemImage: "checkmark.circle.fill")
            #if os(macOS)
                // Match the compact button’s text inset so both labels end the same distance from the switch.
                .padding(.trailing, BrevSpacing.md)
            #endif
                .foregroundStyle(theme.textSecondary.color)
                .shown(presentation.isDefault)
            SettingsButton(String(localized: "Make default", bundle: .module), style: .tertiary) {
                onSetDefaultMailbox(mailbox)
            }
            .disabled(presentation.isDefaultActionDisabled)
            .accessibilityLabel(String(localized: "Make default mailbox \(mailbox.email)", bundle: .module))
            .shown(!presentation.isDefault)
        }
        .brevFont(.footnote, desktopSize: 12)
    }
}

private extension View {
    /// Keeps the view's size in the layout but draws it, and lets it be used,
    /// only when `isShown`.
    func shown(_ isShown: Bool) -> some View {
        opacity(isShown ? 1 : 0)
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
    }
}

#if os(iOS)
private extension View {
    /// Pops the pushed page when the thing it describes disappears (an account
    /// removed from the detail page), instead of leaving a stale form behind.
    func dismissesWhen(absent isPresent: Bool) -> some View {
        modifier(DismissWhenAbsent(isPresent: isPresent))
    }
}

private struct DismissWhenAbsent: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let isPresent: Bool

    func body(content: Content) -> some View {
        content.onChange(of: isPresent) { _, present in
            if !present { dismiss() }
        }
    }
}
#endif
