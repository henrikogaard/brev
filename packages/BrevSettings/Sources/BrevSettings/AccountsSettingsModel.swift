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
import Foundation
import Observation

/// The signed-in accounts and what can be done with them, shared by the account
/// list and each account's page. Settings keeps one while it is open.
@MainActor
@Observable
final class AccountsSettingsModel {
    /// What the app does with an account when someone asks for it in Settings.
    struct Actions {
        var add: () async -> Void = {}
        var setDefault: (BrevAccount) async -> Void = { _ in }
        var signOut: (BrevAccount) async -> Void = { _ in }
        /// Removes the account and its linked PIM sources. The second argument
        /// says whether to delete what those sources have cached too.
        var remove: (BrevAccount, Bool) async -> Void = { _, _ in }
        /// Lists the PIM sources linked to an account, so the removal dialog can
        /// name them instead of silently orphaning them (ADR-0072).
        var linkedSources: @MainActor (BrevAccount.ID) async -> [PIMSource] = { _ in [] }
        /// Whether removing the account or signing out of it can sign Brev out on other devices.
        var affectsOtherDevices: @MainActor (BrevAccount) async -> Bool = { _ in false }
        /// Counts the offline changes that removing these sources would delete.
        var unsyncedChangeCount: @MainActor ([PIMSource.ID]) async -> Int = { _ in 0 }
        /// Signs in to an account a backup brought back. The app opens its add-account
        /// flow with what the backup knew about the account.
        var signInRestored: (AccountBackupEntry) -> Void = { _ in }
    }

    private(set) var accounts: [BrevAccount]
    private(set) var currentAccountID: BrevAccount.ID?
    private(set) var isAdding = false
    /// Accounts being signed out of or removed.
    private(set) var leavingAccountIDs: Set<BrevAccount.ID> = []
    private(set) var mailboxPreferences = MailboxSourcePreferences.defaults
    private(set) var mailboxErrors: [BrevAccount.ID: String] = [:]
    /// Undismissed conflicts from changes made offline.
    var conflicts: [BrevAccount.ID: [ReplayConflict]] = [:]
    private var mailboxes: [BrevAccount.ID: [Mailbox]] = [:]
    private var loadingAccountIDs: Set<BrevAccount.ID> = []

    let isAddAvailable: Bool
    @ObservationIgnored let backend: @MainActor (BrevAccount.ID) -> (any MailBackend)?
    @ObservationIgnored let actions: Actions
    @ObservationIgnored private let settingsStore: SettingsPersistenceStore

    init(
        accounts: [BrevAccount] = [],
        currentAccountID: BrevAccount.ID? = nil,
        isAddAvailable: Bool = true,
        settingsStore: SettingsPersistenceStore = .standard,
        actions: Actions = Actions(),
        backend: @MainActor @escaping (BrevAccount.ID) -> (any MailBackend)? = { _ in nil }
    ) {
        self.accounts = accounts
        self.currentAccountID = currentAccountID
        self.isAddAvailable = isAddAvailable
        self.settingsStore = settingsStore
        self.actions = actions
        self.backend = backend
    }

    /// Follows the account store until the surrounding task is cancelled.
    func observe(_ store: any AccountStore) async {
        accounts = await store.accounts
        currentAccountID = await store.current?.id
        for await snapshot in store.subscribe() {
            accounts = snapshot
            currentAccountID = await store.current?.id
        }
    }

    func account(_ id: BrevAccount.ID) -> BrevAccount? {
        accounts.first { $0.id == id }
    }

    /// Nothing else can be started while an account is on its way in or out.
    var isBusy: Bool { isAdding || !leavingAccountIDs.isEmpty }

    // MARK: - Mailboxes

    func mailboxes(of accountID: BrevAccount.ID) -> [Mailbox] {
        mailboxes[accountID] ?? []
    }

    /// Whether any account is asking its server for its mailboxes.
    var isLoading: Bool { !loadingAccountIDs.isEmpty }

    /// The stored choice lists the mailboxes that are on. Changing it while an
    /// account is unreachable would leave that account out, so it has to wait.
    var knowsEveryMailbox: Bool { accounts.allSatisfy { mailboxes[$0.id] != nil } }

    /// Whether an account's mailboxes are on their way for the first time.
    func isLoadingMailboxes(of accountID: BrevAccount.ID) -> Bool {
        loadingAccountIDs.contains(accountID) && mailboxes[accountID] == nil
    }

    /// Loads the mailboxes and conflicts of every account. One slow server does
    /// not hold up the others.
    func load() async {
        mailboxPreferences = settingsStore.mailboxSourcePreferences()
        await withTaskGroup(of: Void.self) { group in
            for account in accounts {
                group.addTask { await self.load(account) }
            }
        }
    }

    private func load(_ account: BrevAccount) async {
        guard let backend = backend(account.id), loadingAccountIDs.insert(account.id).inserted else { return }
        defer { loadingAccountIDs.remove(account.id) }
        do {
            mailboxes[account.id] = try await backend.mailboxes()
            mailboxErrors[account.id] = nil
        } catch {
            mailboxErrors[account.id] = error.localizedDescription
        }
        await loadConflicts(of: account)
    }

    /// Every mailbox of every account, in the order Settings lists them.
    private var availableSourceIDs: [MailSourceID] {
        accounts.flatMap { account in
            mailboxes(of: account.id).map { MailSourceID(accountID: account.id, mailboxID: $0.id) }
        }
    }

    func mailboxRow(_ mailbox: Mailbox, of account: BrevAccount) -> AccountMailboxRowPresentation {
        AccountMailboxSelectionPresentation.row(
            sourceID: MailSourceID(accountID: account.id, mailboxID: mailbox.id),
            availableSourceIDs: availableSourceIDs,
            preferences: mailboxPreferences
        )
    }

    /// The mailboxes of an account that can be its default: the ones shown in Mail.
    func defaultMailboxChoices(of account: BrevAccount) -> [AccountDefaultMailboxChoice] {
        AccountMailboxSelectionPresentation.defaultChoices(
            accountID: account.id,
            mailboxes: mailboxes(of: account.id),
            availableSourceIDs: availableSourceIDs,
            preferences: mailboxPreferences
        )
    }

    /// Shows a mailbox in Mail or hides it. The last one shown stays.
    func setMailbox(_ mailbox: Mailbox, of account: BrevAccount, isShown: Bool) {
        guard knowsEveryMailbox else { return }
        let sourceID = MailSourceID(accountID: account.id, mailboxID: mailbox.id)
        let available = availableSourceIDs
        var enabled = MailboxSourcePreferencesPolicy.enabledSourceIDs(
            availableSourceIDs: available,
            preferences: mailboxPreferences
        )
        if isShown {
            if !enabled.contains(sourceID) { enabled.append(sourceID) }
        } else {
            guard enabled.count > 1 else { return }
            enabled.removeAll { $0 == sourceID }
        }
        let losesDefault = !isShown && mailboxPreferences.defaultSourceID == sourceID
        saveMailboxes(enabled: enabled, default: losesDefault ? nil : mailboxPreferences.defaultSourceID)
    }

    /// Makes a mailbox the one Brev opens first.
    func setDefaultMailbox(id mailboxID: Mailbox.ID, of account: BrevAccount) {
        guard knowsEveryMailbox else { return }
        let sourceID = MailSourceID(accountID: account.id, mailboxID: mailboxID)
        var enabled = MailboxSourcePreferencesPolicy.enabledSourceIDs(
            availableSourceIDs: availableSourceIDs,
            preferences: mailboxPreferences
        )
        if !enabled.contains(sourceID) { enabled.append(sourceID) }
        saveMailboxes(enabled: enabled, default: sourceID)
        Task { try? await backend(account.id)?.switchMailbox(id: mailboxID) }
    }

    private func saveMailboxes(enabled: [MailSourceID], default defaultSourceID: MailSourceID?) {
        mailboxPreferences = MailboxSourcePreferencesPolicy.normalized(
            availableSourceIDs: availableSourceIDs,
            enabledSourceIDs: enabled,
            defaultSourceID: defaultSourceID,
            preferredDefaultSourceID: preferredDefaultSourceID
        )
        settingsStore.save(mailboxPreferences)
    }

    private var preferredDefaultSourceID: MailSourceID? {
        for account in accounts {
            if let primary = mailboxes(of: account.id).first(where: \.isPrimary) {
                return MailSourceID(accountID: account.id, mailboxID: primary.id)
            }
        }
        return availableSourceIDs.first
    }

    // MARK: - Adding, signing out and removing

    func add() {
        guard !isBusy else { return }
        isAdding = true
        Task {
            await actions.add()
            isAdding = false
        }
    }

    func setDefault(_ account: BrevAccount) {
        guard !isBusy, account.id != currentAccountID else { return }
        Task { await actions.setDefault(account) }
    }

    func signOut(_ account: BrevAccount) {
        leave(account) { await $0.signOut(account) }
    }

    func remove(_ account: BrevAccount, deletingCachedData: Bool) {
        leave(account) { await $0.remove(account, deletingCachedData) }
    }

    private func leave(_ account: BrevAccount, _ action: @escaping (Actions) async -> Void) {
        guard !isBusy else { return }
        leavingAccountIDs.insert(account.id)
        Task {
            await action(actions)
            leavingAccountIDs.remove(account.id)
        }
    }

    /// Finds out what signing out of or removing an account would take with it.
    func consequencesOfLeaving(_ account: BrevAccount) async -> AccountLeavingConsequences {
        let linkedSources = await actions.linkedSources(account.id)
        return await AccountLeavingConsequences(
            linkedSources: linkedSources,
            affectsOtherDevices: actions.affectsOtherDevices(account),
            unsyncedChanges: AccountUnsyncedChanges.load(
                backend: backend(account.id),
                linkedSources: linkedSources,
                linkedSourceCount: actions.unsyncedChangeCount
            )
        )
    }

    // MARK: - Mail status

    /// Whether an account gets its mail, or `nil` when its backend doesn't tell.
    func mailStatus(of account: BrevAccount) async -> AccountMailStatus? {
        guard let backend = backend(account.id), let sourceID = primarySourceID(of: account),
              let reporter = backend.extensionService(SyncHealthReporting.self) else { return nil }
        let health = await reporter.syncHealth(for: sourceID)
        let retryAt = backend.extensionService(MailboxAvailabilityProviding.self)?.retryAvailableAt
        return AccountMailStatus(health: health, retryAt: retryAt)
    }

    /// Gets new mail now. What goes wrong shows in the account's status.
    func refreshMail(of account: BrevAccount) async {
        guard let backend = backend(account.id), let sourceID = primarySourceID(of: account) else { return }
        if let repairer = backend.extensionService(SyncHealthRepairing.self) {
            try? await repairer.retrySync(for: sourceID)
        } else {
            try? await backend.extensionService(MailboxBackgroundRefreshing.self)?.refreshMailbox(for: sourceID)
        }
    }

    // MARK: - Conflicts

    func dismissConflict(_ conflict: ReplayConflict, of account: BrevAccount) async {
        guard let sourceID = primarySourceID(of: account),
              let manager = backend(account.id)?.extensionService(SyncConflictManaging.self) else { return }
        await manager.dismissConflict(id: conflict.id, sourceID: sourceID)
        await loadConflicts(of: account)
    }

    func dismissAllConflicts(of account: BrevAccount) async {
        guard let sourceID = primarySourceID(of: account),
              let manager = backend(account.id)?.extensionService(SyncConflictManaging.self) else { return }
        await manager.dismissAllConflicts(for: sourceID)
        await loadConflicts(of: account)
    }

    /// Whether Brev can try a refused change of the account again. With some
    /// providers it can't, and the user has to make the change anew.
    func canRetryChanges(of account: BrevAccount) -> Bool {
        backend(account.id)?.extensionService(SyncHealthRepairing.self) != nil
    }

    /// Tries one refused change again, or all of them for `nil`. A change that
    /// goes through leaves the list; only the backend can confirm that.
    /// - Returns: Why trying again was not possible.
    func retry(_ conflict: ReplayConflict?, of account: BrevAccount) async -> String? {
        guard let sourceID = primarySourceID(of: account),
              let repairer = backend(account.id)?.extensionService(SyncHealthRepairing.self) else { return nil }
        var problem: String?
        do {
            if let conflict {
                try await repairer.retryConflict(id: conflict.id, sourceID: sourceID)
            } else {
                try await repairer.retrySync(for: sourceID)
            }
        } catch {
            problem = String(localized: "Couldn't try again. \(error.localizedDescription)", bundle: .module)
        }
        await loadConflicts(of: account)
        return problem
    }

    private func loadConflicts(of account: BrevAccount) async {
        guard let sourceID = primarySourceID(of: account),
              let manager = backend(account.id)?.extensionService(SyncConflictManaging.self) else { return }
        conflicts[account.id] = await manager.replayConflicts(for: sourceID)
    }

    /// The mailbox an account's conflicts are kept under.
    private func primarySourceID(of account: BrevAccount) -> MailSourceID? {
        let mailboxes = mailboxes(of: account.id)
        return (mailboxes.first(where: \.isPrimary) ?? mailboxes.first).map {
            MailSourceID(accountID: account.id, mailboxID: $0.id)
        }
    }
}
