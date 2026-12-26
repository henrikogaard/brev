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
@preconcurrency import CoreSpotlight
import Foundation
import Testing

private struct RecordedSpotlightItem: Equatable, Sendable {
    let uniqueIdentifier: String
    let domainIdentifier: String?
    let title: String?
    let authorNames: [String]?
    let authorEmailAddresses: [String]?
    let recipientNames: [String]?
    let recipientEmailAddresses: [String]?
    let contentDescription: String?
    let contentCreationDate: Date?
}

private actor SpySpotlightIndexClient: SpotlightIndexClient {
    private(set) var indexedBatches: [[RecordedSpotlightItem]] = []
    private(set) var deletedIdentifiers: [[String]] = []
    private(set) var deletedDomainIdentifiers: [[String]] = []
    private(set) var deleteAllCount = 0

    var allIndexedItems: [RecordedSpotlightItem] {
        indexedBatches.flatMap { $0 }
    }

    func indexSearchableItems(_ items: [CSSearchableItem]) async throws {
        let recorded = items.map { item in
            RecordedSpotlightItem(
                uniqueIdentifier: item.uniqueIdentifier,
                domainIdentifier: item.domainIdentifier,
                title: item.attributeSet.title,
                authorNames: item.attributeSet.authorNames,
                authorEmailAddresses: item.attributeSet.authorEmailAddresses,
                recipientNames: item.attributeSet.recipientNames,
                recipientEmailAddresses: item.attributeSet.recipientEmailAddresses,
                contentDescription: item.attributeSet.contentDescription,
                contentCreationDate: item.attributeSet.contentCreationDate
            )
        }
        indexedBatches.append(recorded)
    }

    func deleteSearchableItems(withIdentifiers identifiers: [String]) async throws {
        deletedIdentifiers.append(identifiers)
    }

    func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) async throws {
        deletedDomainIdentifiers.append(domainIdentifiers)
    }

    func deleteAllSearchableItems() async throws {
        deleteAllCount += 1
    }
}

private final class MutableFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ initial: Bool) {
        value = initial
    }

    func get() -> Bool {
        lock.withLock { value }
    }

    func set(_ newValue: Bool) {
        lock.withLock { value = newValue }
    }
}

@Suite("CoreSpotlightIndexer")
struct CoreSpotlightIndexerTests {
    private let inboxFolder = Folder(id: "INBOX", name: "Inbox", role: .inbox)
    private let archiveFolder = Folder(id: "Archive", name: "Archive", role: .archive)
    private let trashFolder = Folder(id: "Trash", name: "Trash", role: .trash)
    private let spamFolder = Folder(id: "Junk", name: "Spam", role: .spam)

    private func makeHeader(
        id: String = "msg-1",
        folderID: String = "INBOX",
        subject: String = "Quarterly review",
        snippet: String = "Please review the attached notes before Friday.",
        date: Date = Date(timeIntervalSince1970: 1_760_000_000)
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: "thread-\(id)",
            folderID: folderID,
            from: Correspondent(name: "Alice Example", email: "alice@example.org"),
            to: [Correspondent(name: "Henrik", email: "henrik@example.org")],
            cc: [Correspondent(name: "Bob", email: "bob@example.org")],
            subject: subject,
            snippet: snippet,
            date: date
        )
    }

    @Test("Identifier encodes and decodes arbitrary account, folder, and message IDs")
    func identifierRoundTrip() {
        let cases: [(String, String, String)] = [
            ("imap:alice@example.org", "INBOX", "12345"),
            ("gmail:user+tag/a@example.com", "Work/Q1:2026 & Notes", "<msg-1/2?x=3#4@mail.example.org>"),
            ("konto:æøå", "Mappe ✉️/Arkiv", "melding:42 \"quoted\"")
        ]
        for (accountID, folderID, messageID) in cases {
            let original = CoreSpotlightItemIdentifier(
                accountID: accountID,
                folderID: folderID,
                messageID: messageID
            )
            let encoded = original.uniqueIdentifier
            #expect(encoded.hasPrefix("eu.brevmail.brev.message.v1."))
            #expect(CoreSpotlightItemIdentifier(uniqueIdentifier: encoded) == original)
        }

        #expect(CoreSpotlightItemIdentifier(uniqueIdentifier: "") == nil)
        #expect(CoreSpotlightItemIdentifier(uniqueIdentifier: "wrong.prefix.abc") == nil)
        #expect(CoreSpotlightItemIdentifier(uniqueIdentifier: "eu.brevmail.brev.message.v1.not-valid-base64!") == nil)
        let emptyComponent = CoreSpotlightItemIdentifier(accountID: "", folderID: "INBOX", messageID: "1").uniqueIdentifier
        #expect(CoreSpotlightItemIdentifier(uniqueIdentifier: emptyComponent) == nil)
    }

    @Test("Opt-in disabled gate performs no Spotlight indexing")
    func optInGateBlocksIndexing() async {
        let spy = SpySpotlightIndexClient()
        let indexer = CoreSpotlightIndexer(
            client: spy,
            isEnabled: { false },
            isMockMode: { false }
        )

        await indexer.indexCachedHeaders(
            [makeHeader()],
            accountID: "imap:alice@example.org",
            folders: [inboxFolder]
        )

        #expect(await spy.allIndexedItems.isEmpty)
    }

    @Test("Mock mode and demo accounts never write to or purge Spotlight")
    func mockModeExclusion() async {
        #expect(CoreSpotlightIndexer.isRunningInMockMode(environment: ["BREV_USE_MOCK": "1"]))
        #expect(CoreSpotlightIndexer.isRunningInMockMode(environment: ["BREV_USE_MOCK": "true"]))
        #expect(!CoreSpotlightIndexer.isRunningInMockMode(environment: ["BREV_USE_MOCK": "0"]))

        let spy = SpySpotlightIndexClient()
        let mockIndexer = CoreSpotlightIndexer(
            client: spy,
            isEnabled: { true },
            isMockMode: { true }
        )

        await mockIndexer.indexCachedHeaders(
            [makeHeader()],
            accountID: "imap:alice@example.org",
            folders: [inboxFolder]
        )
        await mockIndexer.removeMessages(accountID: "imap:alice@example.org", folderID: "INBOX", messageIDs: ["msg-1"])
        await mockIndexer.purgeAccount(accountID: "imap:alice@example.org")
        await mockIndexer.purgeAll()
        await mockIndexer.handleSettingsChanged()

        #expect(await spy.allIndexedItems.isEmpty)
        #expect(await spy.deletedIdentifiers.isEmpty)
        #expect(await spy.deletedDomainIdentifiers.isEmpty)
        #expect(await spy.deleteAllCount == 0)

        let liveIndexer = CoreSpotlightIndexer(
            client: spy,
            isEnabled: { true },
            isMockMode: { false }
        )
        await liveIndexer.indexCachedHeaders(
            [makeHeader()],
            accountID: BrevAccount.demoBackendIdentifier,
            folders: [inboxFolder]
        )
        #expect(await spy.allIndexedItems.isEmpty)
    }

    @Test("Trash, Spam, and unknown folders are strictly excluded")
    func trashAndSpamExcluded() async {
        let spy = SpySpotlightIndexClient()
        let indexer = CoreSpotlightIndexer(
            client: spy,
            isEnabled: { true },
            isMockMode: { false }
        )

        let headers = [
            makeHeader(id: "inbox-1", folderID: inboxFolder.id, subject: "Keep inbox"),
            makeHeader(id: "archive-1", folderID: archiveFolder.id, subject: "Keep archive"),
            makeHeader(id: "trash-1", folderID: trashFolder.id, subject: "Skip trash"),
            makeHeader(id: "spam-1", folderID: spamFolder.id, subject: "Skip spam"),
            makeHeader(id: "unknown-1", folderID: "MissingFolder", subject: "Skip unknown")
        ]

        await indexer.indexCachedHeaders(
            headers,
            accountID: "imap:alice@example.org",
            folders: [inboxFolder, archiveFolder, trashFolder, spamFolder]
        )

        let indexed = await spy.allIndexedItems
        #expect(indexed.count == 2)
        let decodedIDs = indexed.compactMap { CoreSpotlightItemIdentifier(uniqueIdentifier: $0.uniqueIdentifier)?.messageID }
        #expect(decodedIDs == ["inbox-1", "archive-1"])
        #expect(indexed.allSatisfy { $0.domainIdentifier == "eu.brevmail.brev.account.imap:alice@example.org" })
    }

    @Test("Sign-in codes and magic links are redacted before indexing")
    func signInCodeRedaction() async {
        let spy = SpySpotlightIndexClient()
        let indexer = CoreSpotlightIndexer(
            client: spy,
            isEnabled: { true },
            isMockMode: { false }
        )

        let otpHeader = makeHeader(
            id: "otp-1",
            subject: "Your verification code is 482910",
            snippet: "Enter verification code 482910 to sign in."
        )
        let linkHeader = makeHeader(
            id: "link-1",
            subject: "Sign in to auth.example.com",
            snippet: "Sign in to auth.example.com: https://auth.example.com/magic?id=abc123"
        )
        let normalHeader = makeHeader(
            id: "normal-1",
            subject: "Weekly update",
            snippet: "Everything is on track for Monday."
        )

        await indexer.indexCachedHeaders(
            [otpHeader, linkHeader, normalHeader],
            accountID: "imap:alice@example.org",
            folders: [inboxFolder]
        )

        let indexed = await spy.allIndexedItems
        #expect(indexed.count == 3)

        let otpItem = indexed[0]
        #expect(otpItem.title?.contains("482910") == false)
        #expect(otpItem.contentDescription?.contains("482910") == false)

        let linkItem = indexed[1]
        #expect(linkItem.contentDescription?.contains("https://auth.example.com/magic?id=abc123") == false)

        let normalItem = indexed[2]
        #expect(normalItem.title == "Weekly update")
        #expect(normalItem.contentDescription == "Everything is on track for Monday.")
        #expect(normalItem.authorNames == ["Alice Example"])
        #expect(normalItem.authorEmailAddresses == ["alice@example.org"])
        #expect(normalItem.recipientNames == ["Henrik", "Bob"])
        #expect(normalItem.recipientEmailAddresses == ["henrik@example.org", "bob@example.org"])
    }

    @Test("Indexing splits headers into bounded batches")
    func boundedBatching() async {
        let spy = SpySpotlightIndexClient()
        let indexer = CoreSpotlightIndexer(
            client: spy,
            isEnabled: { true },
            isMockMode: { false },
            batchSize: 3
        )
        let headers = (1 ... 7).map { makeHeader(id: "msg-\($0)") }

        await indexer.indexCachedHeaders(
            headers,
            accountID: "imap:alice@example.org",
            folders: [inboxFolder]
        )

        let batchCounts = await spy.indexedBatches.map(\.count)
        #expect(batchCounts == [3, 3, 1])
    }

    @Test("Purges immediately on opt-out, account removal, and message removal")
    func purgesOnOptOutAccountRemovalAndMessageRemoval() async {
        let spy = SpySpotlightIndexClient()
        let enabledFlag = MutableFlag(true)
        let indexer = CoreSpotlightIndexer(
            client: spy,
            isEnabled: { enabledFlag.get() },
            isMockMode: { false }
        )

        await indexer.removeMessages(
            accountID: "imap:alice@example.org",
            folderID: "INBOX",
            messageIDs: ["msg-1", "msg-2"]
        )
        let expectedRemoved = [
            CoreSpotlightItemIdentifier(accountID: "imap:alice@example.org", folderID: "INBOX", messageID: "msg-1")
                .uniqueIdentifier,
            CoreSpotlightItemIdentifier(accountID: "imap:alice@example.org", folderID: "INBOX", messageID: "msg-2")
                .uniqueIdentifier
        ]
        #expect(await spy.deletedIdentifiers == [expectedRemoved])

        await indexer.purgeAccount(accountID: "imap:alice@example.org")
        #expect(await spy.deletedDomainIdentifiers == [["eu.brevmail.brev.account.imap:alice@example.org"]])

        enabledFlag.set(false)
        await indexer.handleSettingsChanged()
        #expect(await spy.deleteAllCount == 1)
    }

    @Test("Activity routing policy resolves local accounts and rejects unknown accounts")
    func activityRoutingValidatesAccount() {
        let account = BrevAccount(id: "acct-1", displayName: "Work", emailAddress: "work@example.org")
        let mailbox = Mailbox(id: "mb-1", email: "work@example.org", displayName: "Work")
        let section = MailSourceSection(
            id: MailSourceID(accountID: account.id, mailboxID: mailbox.id),
            account: account,
            mailbox: mailbox,
            folders: [inboxFolder, archiveFolder]
        )

        let valid = MailActivityRoutingPolicy.resolveMessageRoute(
            accountID: "acct-1",
            folderID: archiveFolder.id,
            messageID: "msg-99",
            availableAccountIDs: ["acct-1"],
            visibleSections: [section]
        )
        #expect(valid == MailActivityMessageRoute(
            sourceID: section.id,
            folderID: archiveFolder.id,
            messageID: "msg-99"
        ))

        let otherMailbox = MailSourceID(accountID: account.id, mailboxID: "mb-2")
        let pending = NotificationMailRoute(
            accountID: account.id, folderID: archiveFolder.id, messageID: "msg-99", sourceID: otherMailbox
        )
        #expect(!MailActivityRoutingPolicy.isSourceLoaded(for: pending, in: [section]))
        let ready = NotificationMailRoute(
            accountID: account.id, folderID: archiveFolder.id, messageID: "msg-99", sourceID: section.id
        )
        #expect(MailActivityRoutingPolicy.isSourceLoaded(for: ready, in: [section]))
        let hiddenMailbox = MailActivityRoutingPolicy.resolveMessageRoute(
            accountID: account.id, folderID: archiveFolder.id, messageID: "msg-99",
            availableAccountIDs: [account.id], visibleSections: [section], sourceID: otherMailbox
        )
        #expect(hiddenMailbox == nil)

        let missingAccount = MailActivityRoutingPolicy.resolveMessageRoute(
            accountID: "acct-other",
            folderID: archiveFolder.id,
            messageID: "msg-99",
            availableAccountIDs: ["acct-1"],
            visibleSections: [section]
        )
        #expect(missingAccount == nil)

        // Locally configured account excluded from the active profile must also be rejected.
        let hiddenAccount = MailActivityRoutingPolicy.resolveMessageRoute(
            accountID: "acct-1",
            folderID: archiveFolder.id,
            messageID: "msg-99",
            availableAccountIDs: ["acct-1"],
            visibleSections: []
        )
        #expect(hiddenAccount == nil)
    }

    @Test("Purging an account mid-batch invalidates pending batches and leaves zero indexed items")
    func purgeAccountInvalidatesInFlightBatches() async {
        actor BlockingSpotlightClient: SpotlightIndexClient {
            private(set) var storedByDomain: [String: [String]] = [:]
            private(set) var indexBatchCallCount = 0
            private var firstBatchEntered: CheckedContinuation<Void, Never>?
            private var releaseFirstBatch: CheckedContinuation<Void, Never>?
            private var hasEnteredFirstBatch = false

            func waitForFirstBatch() async {
                if hasEnteredFirstBatch { return }
                await withCheckedContinuation { continuation in
                    firstBatchEntered = continuation
                }
            }

            func resumeFirstBatch() {
                releaseFirstBatch?.resume()
                releaseFirstBatch = nil
            }

            func indexSearchableItems(_ items: [CSSearchableItem]) async throws {
                indexBatchCallCount += 1
                if indexBatchCallCount == 1 {
                    hasEnteredFirstBatch = true
                    firstBatchEntered?.resume()
                    firstBatchEntered = nil
                    await withCheckedContinuation { continuation in
                        releaseFirstBatch = continuation
                    }
                }
                for item in items {
                    let domain = item.domainIdentifier ?? ""
                    storedByDomain[domain, default: []].append(item.uniqueIdentifier)
                }
            }

            func deleteSearchableItems(withIdentifiers identifiers: [String]) async throws {
                let toRemove = Set(identifiers)
                for key in storedByDomain.keys {
                    storedByDomain[key]?.removeAll { toRemove.contains($0) }
                }
            }

            func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) async throws {
                for domain in domainIdentifiers {
                    storedByDomain[domain] = []
                }
            }

            func deleteAllSearchableItems() async throws {
                storedByDomain.removeAll()
            }
        }

        let client = BlockingSpotlightClient()
        let indexer = CoreSpotlightIndexer(
            client: client,
            isEnabled: { true },
            isMockMode: { false },
            batchSize: 2
        )
        let accountID = "imap:removed@example.org"
        let headers = (1 ... 6).map { makeHeader(id: "msg-\($0)") }

        let indexTask = Task {
            await indexer.indexCachedHeaders(headers, accountID: accountID, folders: [inboxFolder])
        }

        await client.waitForFirstBatch()
        await indexer.purgeAccount(accountID: accountID)
        await client.resumeFirstBatch()
        await indexTask.value

        #expect(await client.indexBatchCallCount == 1)
        let domain = CoreSpotlightIndexer.domainIdentifier(for: accountID)
        #expect(await (client.storedByDomain[domain] ?? []).isEmpty)
    }
}
