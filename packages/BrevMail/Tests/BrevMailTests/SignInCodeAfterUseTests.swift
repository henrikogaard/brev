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
@testable import BrevMail
import BrevSettings
import Foundation
import Testing

@MainActor
private final class FakeAfterUseExecutor: SignInCodeAfterUseExecuting {
    var archiveAvailable = true
    private(set) var canArchiveSources: [MailSourceID?] = []
    var markReadResult = true
    private(set) var markedRead: [NotificationMailRoute] = []
    private(set) var archived: [NotificationMailRoute] = []

    func markRead(route: NotificationMailRoute) async -> Bool {
        markedRead.append(route)
        return markReadResult
    }

    func archive(route: NotificationMailRoute) async -> Bool {
        archived.append(route)
        return true
    }

    func canArchive(accountID: String, sourceID: MailSourceID?) async -> Bool {
        canArchiveSources.append(sourceID)
        return archiveAvailable
    }
}

@Suite("Sign-in code after-use action (#239, ADR-0088)")
@MainActor
struct SignInCodeAfterUseTests {
    private let message = SignInCodeUsedMessage(accountID: "acct-1", messageID: "msg-1", folderID: "INBOX")
    private let route = NotificationMailRoute(accountID: "acct-1", folderID: "INBOX", messageID: "msg-1")

    private func dispatcher(
        _ action: SignInCodeSettings.AfterUseAction,
        executor: FakeAfterUseExecutor
    ) -> SignInCodeAfterUseDispatcher {
        var settings = SignInCodeSettings()
        settings.setAccountOverride(accountID: "acct-1", codesEnabled: true, linksEnabled: true, afterUse: action)
        // Another account keeps a different choice and must stay untouched.
        settings.setAccountOverride(accountID: "acct-2", codesEnabled: true, linksEnabled: true, afterUse: .archive)
        return SignInCodeAfterUseDispatcher(settings: { settings }, executor: executor)
    }

    @Test("Leave unchanged does nothing")
    func leaveUnchanged() async {
        let executor = FakeAfterUseExecutor()
        await dispatcher(.leaveUnchanged, executor: executor).apply(to: message)
        #expect(executor.markedRead.isEmpty)
        #expect(executor.archived.isEmpty)
    }

    @Test("Mark as read marks only the used message")
    func markRead() async {
        let executor = FakeAfterUseExecutor()
        await dispatcher(.markRead, executor: executor).apply(to: message)
        #expect(executor.markedRead == [route])
        #expect(executor.archived.isEmpty)
    }

    @Test("Archive archives only the used message")
    func archive() async {
        let executor = FakeAfterUseExecutor()
        await dispatcher(.archive, executor: executor).apply(to: message)
        #expect(executor.archived == [route])
        #expect(executor.markedRead.isEmpty)
    }

    @Test("Archive without an Archive destination does nothing")
    func archiveWithoutCapability() async {
        let executor = FakeAfterUseExecutor()
        executor.archiveAvailable = false
        await dispatcher(.archive, executor: executor).apply(to: message)
        #expect(executor.archived.isEmpty)
        #expect(executor.markedRead.isEmpty)
    }

    @Test("An account with no record, or a message without a folder, does nothing")
    func missingRecordOrFolder() async {
        let executor = FakeAfterUseExecutor()
        let unknown = SignInCodeUsedMessage(accountID: "acct-9", messageID: "msg-1", folderID: "INBOX")
        await dispatcher(.archive, executor: executor).apply(to: unknown)
        let noFolder = SignInCodeUsedMessage(accountID: "acct-1", messageID: "msg-1", folderID: nil)
        await dispatcher(.archive, executor: executor).apply(to: noFolder)
        #expect(executor.archived.isEmpty)
        #expect(executor.markedRead.isEmpty)
    }

    @Test("The message's mail source reaches both the archive check and the action")
    func sourceIDIsCarried() async {
        let executor = FakeAfterUseExecutor()
        let source = MailSourceID(accountID: "acct-1", mailboxID: "shared-1")
        let used = SignInCodeUsedMessage(accountID: "acct-1", messageID: "msg-1", folderID: "INBOX", sourceID: source)
        await dispatcher(.archive, executor: executor).apply(to: used)
        #expect(executor.canArchiveSources == [source])
        #expect(executor.archived == [NotificationMailRoute(
            accountID: "acct-1", folderID: "INBOX", messageID: "msg-1", sourceID: source
        )])
        await dispatcher(.markRead, executor: executor).apply(to: used)
        #expect(executor.markedRead.first?.sourceID == source)
    }

    @Test("A failed action is swallowed without retry")
    func failureIsSilent() async {
        let executor = FakeAfterUseExecutor()
        executor.markReadResult = false
        await dispatcher(.markRead, executor: executor).apply(to: message)
        #expect(executor.markedRead.count == 1)
    }

    @Test("The real executor reports no Archive destination for an unconnected account")
    func realExecutorCannotArchiveUnknownAccount() async {
        let executor = NotificationActionExecutor(backendsProvider: { [] })
        #expect(await !executor.canArchive(accountID: "acct-1"))
    }

    @Test("The real executor archives through the mock backend's Archive folder")
    func realExecutorArchives() async throws {
        let backend = MockBackend(account: BrevAccount(id: "acct-1", displayName: "P", emailAddress: "p@example.com"))
        try await backend.connect()
        let inbox = try #require(try await backend.folders().first { $0.role == .inbox })
        let first = try #require(try await backend.messages(in: inbox, pageToken: nil).headers.first)
        let executor = NotificationActionExecutor(backendsProvider: { [backend] })
        #expect(await executor.canArchive(accountID: "acct-1"))
        var settings = SignInCodeSettings()
        settings.setAccountOverride(accountID: "acct-1", codesEnabled: true, linksEnabled: false, afterUse: .archive)
        await SignInCodeAfterUseDispatcher(settings: { settings }, executor: executor)
            .apply(to: SignInCodeUsedMessage(accountID: "acct-1", messageID: first.id, folderID: inbox.id))
        let remaining = try await backend.messages(in: inbox, pageToken: nil).headers.map(\.id)
        #expect(!remaining.contains(first.id))
    }
}
