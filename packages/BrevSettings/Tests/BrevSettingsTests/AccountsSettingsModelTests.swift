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
@testable import BrevSettings
import Foundation
import Testing

/// The account list and each account's page share one model.
@Suite("Accounts in Settings")
@MainActor
struct AccountsSettingsModelTests {
    private static let home = BrevAccount(id: "home", displayName: "Home", emailAddress: "robin@example.org")
    private static let work = BrevAccount(id: "work", displayName: "Work", emailAddress: "robin@example.com")
    private static let inbox = Mailbox(id: "home-main", email: "robin@example.org", displayName: "Robin", isPrimary: true)
    private static let team = Mailbox(id: "home-team", email: "team@example.org", displayName: "Team")
    private static let office = Mailbox(id: "work-main", email: "robin@example.com", displayName: "Robin", isPrimary: true)

    private let store: SettingsPersistenceStore
    private let homeServer = SampleMailBackend(home, mailboxes: [inbox, team])
    private let workServer = SampleMailBackend(work, mailboxes: [office])

    init() throws {
        store = try SettingsPersistenceStore(defaults: #require(UserDefaults(suiteName: "Accounts-" + UUID().uuidString)))
    }

    private func model(_ actions: AccountsSettingsModel.Actions = .init()) -> AccountsSettingsModel {
        AccountsSettingsModel(
            accounts: [Self.home, Self.work], currentAccountID: Self.home.id, settingsStore: store, actions: actions,
            backend: { [homeServer, workServer] id in id == Self.home.id ? homeServer : workServer }
        )
    }

    private func isShown(_ mailbox: Mailbox, of account: BrevAccount, in model: AccountsSettingsModel) -> Bool {
        model.mailboxRow(mailbox, of: account).isEnabled
    }

    // MARK: Mailboxes

    @Test("a mailbox can be hidden and shown again")
    func hiding() async {
        let model = model()
        await model.load()
        #expect(model.knowsEveryMailbox && !model.isLoading)

        model.setMailbox(Self.team, of: Self.home, isShown: false)
        #expect(!isShown(Self.team, of: Self.home, in: model))
        #expect(isShown(Self.inbox, of: Self.home, in: model))
        #expect(isShown(Self.office, of: Self.work, in: model))
        #expect(store.mailboxSourcePreferences() == model.mailboxPreferences)

        model.setMailbox(Self.team, of: Self.home, isShown: true)
        #expect(isShown(Self.team, of: Self.home, in: model))
    }

    @Test("an unreachable account keeps its mailboxes: nothing changes until it answers")
    func unreachable() async {
        workServer.mailboxList = nil
        let model = model()
        await model.load()
        #expect(!model.knowsEveryMailbox)
        #expect(model.mailboxErrors == [Self.work.id: "The server did not answer."])

        let before = store.mailboxSourcePreferences()
        model.setMailbox(Self.team, of: Self.home, isShown: false)
        model.setDefaultMailbox(id: Self.team.id, of: Self.home)
        #expect(store.mailboxSourcePreferences() == before)

        workServer.mailboxList = [Self.office]
        await model.load()
        #expect(model.knowsEveryMailbox && model.mailboxErrors.isEmpty)
        model.setMailbox(Self.team, of: Self.home, isShown: false)
        #expect(isShown(Self.office, of: Self.work, in: model))
        #expect(!isShown(Self.team, of: Self.home, in: model))
    }

    @Test("hiding the default mailbox makes another one the default")
    func hidingTheDefault() async throws {
        let model = model()
        await model.load()
        model.setDefaultMailbox(id: Self.team.id, of: Self.home)
        #expect(model.mailboxRow(Self.team, of: Self.home).isDefault)

        model.setMailbox(Self.team, of: Self.home, isShown: false)
        #expect(!model.mailboxRow(Self.team, of: Self.home).isDefault)
        #expect(model.mailboxRow(Self.inbox, of: Self.home).isDefault)
        // A hidden mailbox is not offered as the default.
        #expect(model.defaultMailboxChoices(of: Self.home).map(\.mailboxID) == [Self.inbox.id])
    }

    @Test("choosing a hidden mailbox as the default shows it")
    func defaultShowsMailbox() async {
        let model = model()
        await model.load()
        model.setMailbox(Self.team, of: Self.home, isShown: false)
        model.setDefaultMailbox(id: Self.team.id, of: Self.home)
        #expect(isShown(Self.team, of: Self.home, in: model))
        await eventually { homeServer.openedMailboxID == Self.team.id }
    }

    @Test("the last mailbox stays")
    func lastMailbox() async {
        let model = model()
        await model.load()
        model.setMailbox(Self.office, of: Self.work, isShown: false)
        model.setMailbox(Self.team, of: Self.home, isShown: false)
        #expect(!model.mailboxRow(Self.inbox, of: Self.home).canToggle)

        model.setMailbox(Self.inbox, of: Self.home, isShown: false)
        #expect(isShown(Self.inbox, of: Self.home, in: model))
    }

    // MARK: Adding and leaving

    @Test("one account at a time comes or goes")
    func oneAtATime() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        var left: [String] = []
        var added = 0
        let model = model(.init(
            add: { added += 1 },
            signOut: { account in
                for await _ in gate {
                    break
                }
                left.append(account.id)
            },
            remove: { account, _ in left.append(account.id) }
        ))
        model.signOut(Self.home)
        #expect(model.isBusy && model.leavingAccountIDs == [Self.home.id])

        model.remove(Self.work, deletingCachedData: true)
        model.add()
        #expect(model.leavingAccountIDs == [Self.home.id] && !model.isAdding)

        open.yield()
        await eventually { !model.isBusy }
        #expect(left == [Self.home.id] && added == 0)

        model.add()
        await eventually { added == 1 && !model.isBusy }
    }

    @Test("the default account changes only to another one")
    func defaultAccount() async {
        var chosen: [String] = []
        let model = model(.init(setDefault: { chosen.append($0.id) }))
        model.setDefault(Self.home)
        model.setDefault(Self.work)
        await eventually { !chosen.isEmpty }
        #expect(chosen == [Self.work.id])
    }

    @Test("the question before leaving counts everything that would be lost")
    func consequences() async {
        homeServer.unsyncedChanges = 4
        let calendar = PIMSource(
            id: "cal", kind: .calendar, provider: .google, linkedAccountID: Self.home.id, displayName: "Calendar"
        )
        let model = model(.init(
            linkedSources: { $0 == Self.home.id ? [calendar] : [] },
            affectsOtherDevices: { $0.id == Self.home.id },
            unsyncedChangeCount: { $0 == ["cal"] ? 2 : 0 }
        ))
        let home = await model.consequencesOfLeaving(Self.home)
        #expect(home.linkedSources == [calendar] && home.affectsOtherDevices)
        #expect(home.unsyncedChanges == .init(mail: 4, linkedSources: 2))

        let work = await model.consequencesOfLeaving(Self.work)
        #expect(work.linkedSources.isEmpty && !work.affectsOtherDevices && work.unsyncedChanges == .init())
    }

    @Test("the list follows the account store")
    func followsTheStore() async {
        let accountStore = InMemoryAccountStore(accounts: [Self.home, Self.work], current: Self.home)
        let model = AccountsSettingsModel(settingsStore: store)
        let following = Task { await model.observe(accountStore) }
        defer { following.cancel() }
        await eventually { model.accounts.count == 2 && model.currentAccountID == Self.home.id }
        #expect(model.account(Self.work.id) == Self.work)

        await eventually {
            // The store tells only those who already listen.
            await accountStore.remove(Self.home.id)
            return model.accounts == [Self.work] && model.currentAccountID == Self.work.id
        }
    }

    // MARK: Mail status

    @Test("an account that can't get mail says why and when Brev tries again")
    func explainsAPause() async throws {
        let model = model()
        await model.load()
        let retryAt = Date.now.addingTimeInterval(600)
        homeServer.health = .sample(state: .providerError, updatedAt: .now, reason: "The server is busy.")
        homeServer.retryAvailableAt = retryAt
        let paused = try #require(await model.mailStatus(of: Self.home))
        let problem = try #require(paused.problem)
        #expect(problem.hasPrefix("The server is busy."))
        #expect(problem.contains(retryAt.formatted(date: .omitted, time: .shortened)))
        #expect(paused.freshness != nil)
        // The server refuses until then, so there is nothing to press.
        #expect(!paused.canRetry)

        // A pause nobody has explained still says something.
        homeServer.health = .sample(state: .healthy)
        #expect(await model.mailStatus(of: Self.home)?.problem?.isEmpty == false)
    }

    @Test("a failed account can be tried again, but not when it needs a new sign-in")
    func triesAgain() async throws {
        let model = model()
        await model.load()
        homeServer.health = .sample(state: .providerError, reason: "The connection was lost.")
        homeServer.healthAfterRefresh = .sample(state: .healthy, updatedAt: .now)
        let failed = try #require(await model.mailStatus(of: Self.home))
        #expect(failed.problem == "The connection was lost." && failed.canRetry)

        await model.refreshMail(of: Self.home)
        let updated = try #require(await model.mailStatus(of: Self.home))
        #expect(updated.problem == nil && !updated.canRetry && updated.freshness != nil)

        homeServer.health = .sample(state: .authenticationRequired, reason: "Sign in again.")
        let refused = try #require(await model.mailStatus(of: Self.home))
        #expect(refused.problem == "Sign in again." && !refused.canRetry)
    }

    @Test("an account shows no status until it has something to tell")
    func nothingToTell() {
        #expect(AccountMailStatus(health: .sample(state: .healthy), retryAt: nil).isEmpty)
        let syncing = AccountMailStatus(health: .sample(state: .syncing, updatedAt: .now), retryAt: nil)
        let updated = AccountMailStatus(health: .sample(state: .healthy, updatedAt: .now), retryAt: nil)
        #expect(syncing.problem == nil && !syncing.isEmpty && syncing != updated)
    }

    // MARK: Conflicts

    @Test("a conflict goes away for that account when it is dismissed")
    func conflicts() async {
        let conflicts = ["Archive", "Sent"].map {
            ReplayConflict(
                id: UUID(), folderName: $0, operationDescription: "Move", failureReason: "Gone", detectedAt: .distantPast
            )
        }
        homeServer.conflicts = conflicts
        let model = model()
        await model.load()
        #expect(model.conflicts[Self.home.id] == conflicts && model.conflicts[Self.work.id] == [])

        await model.dismissConflict(conflicts[0], of: Self.home)
        #expect(model.conflicts[Self.home.id] == [conflicts[1]])
        await model.dismissAllConflicts(of: Self.home)
        #expect(model.conflicts[Self.home.id] == [])
    }

    @Test("trying a refused change again is offered only where Brev can do it")
    func tryingAgain() {
        let server: any MailBackend = MockBackend(account: Self.home, automaticDeliveryEnabled: false)
        let other: any MailBackend = workServer
        let model = AccountsSettingsModel(
            accounts: [Self.home, Self.work], currentAccountID: Self.home.id, settingsStore: store, actions: .init(),
            backend: { $0 == Self.home.id ? server : other }
        )
        #expect(model.canRetryChanges(of: Self.home))
        #expect(!model.canRetryChanges(of: Self.work))
    }
}

/// Waits until something that runs in a task of its own has happened.
@MainActor
func eventually(
    _ happened: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
    for _ in 0 ..< 2000 {
        if await happened() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("It never happened.", sourceLocation: sourceLocation)
}
