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
import Foundation

/// A mail service that answers only what the account and rule pages ask for.
@MainActor
final class SampleMailBackend: MailBackend, ServerRuleManaging, SyncConflictManaging, SyncHealthReporting,
    MailboxAvailabilityProviding, MailboxBackgroundRefreshing {
    struct Unreachable: LocalizedError {
        var errorDescription: String? { "The server did not answer." }
    }

    nonisolated let account: BrevAccount
    nonisolated let capabilities: BackendCapabilities
    nonisolated let ruleFeatures: ServerRuleFeatures

    /// The mailboxes of the account, or `nil` while its server cannot be reached.
    var mailboxList: [Mailbox]?
    var conflicts: [ReplayConflict] = []
    var unsyncedChanges = 0
    private(set) var openedMailboxID: Mailbox.ID?

    /// How the mail of the account is doing.
    var health: AccountSyncHealth?
    nonisolated(unsafe) var retryAvailableAt: Date?
    /// What the next try to get mail leaves behind.
    var healthAfterRefresh: AccountSyncHealth?

    var folderList: [Folder] = []
    var rules: [ServerRule] = []
    /// What the next changes to the rules run into, in this order. After that they succeed.
    var ruleFailures: [any Error] = []
    /// The ID a saved rule gets, when the service replaces a rule instead of changing it.
    var newRuleID: ServerRule.ID?
    private(set) var timesRulesWereLoaded = 0
    /// Happens while the list of rules, a changed rule or a copy is on its way back.
    var onTheWay: (() async -> Void)?

    init(
        _ account: BrevAccount = BrevAccount(id: "acct-1", displayName: "Me", emailAddress: "me@example.org"),
        mailboxes: [Mailbox]? = [],
        capabilities: BackendCapabilities = [],
        ruleFeatures: ServerRuleFeatures = [.names, .disabling]
    ) {
        self.account = account
        self.capabilities = capabilities
        self.ruleFeatures = ruleFeatures
        mailboxList = mailboxes
    }

    nonisolated func extensionService<Service>(_: Service.Type) -> Service? { self as? Service }

    func mailboxes() async throws -> [Mailbox] {
        guard let mailboxList else { throw Unreachable() }
        return mailboxList
    }

    func currentMailbox() async throws -> Mailbox {
        guard let mailbox = mailboxList?.first else { throw Unreachable() }
        return mailbox
    }

    func switchMailbox(id: String) async throws { openedMailboxID = id }
    func unsyncedChangeCount() async -> Int { unsyncedChanges }

    // MARK: Rules

    func serverRules(for _: MailSourceID) async throws -> [ServerRule] {
        timesRulesWereLoaded += 1
        let answer = rules
        await passTime()
        return answer
    }

    private func passTime() async {
        let happens = onTheWay
        onTheWay = nil
        await happens?()
    }

    func saveServerRule(_ rule: ServerRule, sourceID _: MailSourceID) async throws -> ServerRule {
        await passTime()
        if !ruleFailures.isEmpty { throw ruleFailures.removeFirst() }
        guard let newRuleID else { return rule }
        return ServerRule(
            id: newRuleID, name: rule.name, isEnabled: rule.isEnabled, conditions: rule.conditions, actions: rule.actions
        )
    }

    func deleteServerRule(id: String, sourceID _: MailSourceID) async throws {
        await passTime()
        if !ruleFailures.isEmpty { throw ruleFailures.removeFirst() }
        rules.removeAll { $0.id == id }
    }

    func reorderServerRules(ids _: [String], sourceID _: MailSourceID) async throws { fatalError("unused") }

    // MARK: Mail status

    func syncHealth(for sourceID: MailSourceID) async -> AccountSyncHealth {
        health ?? .sample(sourceID: sourceID, state: .healthy)
    }

    nonisolated func hasIncompleteCache(in _: Folder) -> Bool { false }

    func refreshMailbox(for _: MailSourceID) async throws {
        health = healthAfterRefresh
    }

    // MARK: Conflicts

    func replayConflicts(for _: MailSourceID) async -> [ReplayConflict] { conflicts }
    func dismissConflict(id: UUID, sourceID _: MailSourceID) async { conflicts.removeAll { $0.id == id } }
    func dismissAllConflicts(for _: MailSourceID) async { conflicts = [] }

    // MARK: Not asked for

    func connect() async throws {}
    func disconnect() async {}
    nonisolated func subscribeToChanges() -> AsyncStream<MailEvent> { AsyncStream { $0.finish() } }
    func replayOfflineMutations() async {}
    func folders() async throws -> [Folder] { folderList }
    func refresh(folder _: Folder) async throws { fatalError("unused") }
    func createFolder(name _: String, parentID _: Folder.ID?) async throws -> Folder { fatalError("unused") }
    func renameFolder(id _: Folder.ID, name _: String) async throws -> Folder { fatalError("unused") }
    func deleteFolder(id _: Folder.ID) async throws { fatalError("unused") }
    func flushFolder(id _: Folder.ID) async throws { fatalError("unused") }
    func applyRetention(folderID _: Folder.ID, retentionDays _: Int?, keepsBodies _: Bool) async {}
    func messages(in _: Folder, pageToken _: String?) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) { fatalError("unused") }
    func body(for _: String) async throws -> MessageBody { fatalError("unused") }
    func downloadAttachment(_: BrevBackend.Attachment) async throws -> Data { fatalError("unused") }
    func setRead(_: Bool, for _: [String]) async throws { fatalError("unused") }
    func setFlagged(_: Bool, for _: [String]) async throws { fatalError("unused") }
    func setFlagColor(_: FlagColor?, for _: [String]) async throws { fatalError("unused") }
    func move(messageIDs _: [String], to _: Folder) async throws { fatalError("unused") }
    func delete(messageIDs _: [String]) async throws { fatalError("unused") }
    func save(draft _: Draft) async throws -> Draft { fatalError("unused") }
    func uploadAttachment(draftID _: String, data _: Data, filename _: String, mimeType _: String) async throws -> String {
        fatalError("unused")
    }

    func discard(draftID _: String) async throws { fatalError("unused") }
    func send(draft _: Draft) async throws -> SendResult { fatalError("unused") }
    func listAliases() async throws -> [ServerAlias] { fatalError("unused") }
    func listServerSignatures() async throws -> [ServerSignature] { fatalError("unused") }
    func setJunk(_: Bool, for _: [String]) async throws { fatalError("unused") }
    func blockSender(email _: String) async throws { fatalError("unused") }
    func search(_: SearchQuery) async throws -> [MessageHeader] { fatalError("unused") }
    func calendarEvent(from _: String) async throws -> CalendarEvent { fatalError("unused") }
    func replyToCalendarInvite(messageID _: String, response _: AttendeeState) async throws { fatalError("unused") }
}

extension AccountSyncHealth {
    /// An account that is `state`, with nothing waiting.
    static func sample(
        sourceID: MailSourceID = MailSourceID(accountID: "home", mailboxID: "home-main"),
        state: SyncHealthState,
        updatedAt: Date? = nil,
        reason: String? = nil
    ) -> AccountSyncHealth {
        AccountSyncHealth(
            sourceID: sourceID, state: state, lastSuccessfulSyncAt: updatedAt, lastErrorDescription: reason,
            indexStatus: .notBuilt, cacheSizeBytes: 0, pendingMutationCount: 0
        )
    }
}
