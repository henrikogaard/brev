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

@testable import BrevBackend
import Foundation
import Testing

@Suite("IMAP sync health during an import")
struct IMAPImportMetricsTests {
    private static let configuration = FakeIMAPServer.configuration
    private static let account = BrevAccount(
        id: configuration.accountID, displayName: "Person", emailAddress: configuration.emailAddress
    )
    private static let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)

    @Test("sync health counts the index at most every two seconds during an import, and anew when it ends")
    func importMetrics() async throws {
        let index = CountingIndex()
        let gate = Gate()
        let backend = IMAPSMTPBackend(
            account: Self.account, configuration: Self.configuration, credential: FakeIMAPServer.credential(),
            listFolders: { _, _ in
                [IMAPFolderListing(path: "INBOX", displayName: "Inbox", delimiter: "/", flags: [], role: .inbox)]
            },
            listMessages: { _, _, _, _, _ in
                await gate.wait()
                return IMAPMessageListingPage(messages: [])
            },
            localSearchIndex: index
        )
        try await backend.connect()
        let rebuild = Task { try await backend.rebuildSearchIndex(for: Self.sourceID) }
        await gate.waitUntilReached()

        for _ in 0 ..< 5 {
            let health = await backend.syncHealth(for: Self.sourceID)
            #expect(health.state == .indexing)
            #expect(health.localSearchIndexMetrics?.indexedHeaderCount == 1)
        }
        #expect(await index.reads == 1)

        await gate.open()
        try await rebuild.value
        #expect(await backend.syncHealth(for: Self.sourceID).localSearchIndexMetrics?.indexedHeaderCount == 2)
        #expect(await backend.syncHealth(for: Self.sourceID).localSearchIndexMetrics?.indexedHeaderCount == 3)
    }

    private actor Gate {
        private var isOpen = false
        private var isReached = false

        func wait() async {
            isReached = true
            while !isOpen {
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
        }

        func waitUntilReached() async {
            while !isReached {
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
        }

        func open() { isOpen = true }
    }
}

/// Reports one more header each time it is asked.
private actor CountingIndex: MailLocalSearchIndex {
    private(set) var reads = 0

    func metrics(for _: BrevAccount) async -> LocalSearchIndexMetrics? {
        reads += 1
        return LocalSearchIndexMetrics(
            databaseBytes: 0, indexedHeaderCount: reads, cachedBodyCount: 0, searchDocumentCount: 0, syncedFolderCount: 0
        )
    }

    func cachedHeaders(for _: Folder, account _: BrevAccount, pageToken _: String?) async
        -> (headers: [MessageHeader], nextPageToken: String?)? { nil }
    func cachedRawMessage(for _: MessageHeader.ID, account _: BrevAccount) async -> Data? { nil }
    func storeRawMessage(_: Data, for _: MessageHeader.ID, account _: BrevAccount) async {}
    func indexBodyText(_: String, for _: MessageHeader.ID, account _: BrevAccount) async {}
    func search(_: SearchQuery, account _: BrevAccount, limit _: Int) async -> [MessageHeader] { [] }
    func storeHeaders(_: [MessageHeader], account _: BrevAccount) async {}
    func deleteMessages(_: [MessageHeader.ID], account _: BrevAccount) async {}
    func deleteRawMessages(_: [MessageHeader.ID], account _: BrevAccount) async {}
    func deleteRawMessages(inFolder _: Folder.ID, account _: BrevAccount) async {}
    func deleteRawMessages(inFolder _: Folder.ID, except _: Set<MessageHeader.ID>, account _: BrevAccount) async {}
    func clearFolder(folderID _: Folder.ID, account _: BrevAccount) async {}
    func clearAccount(_: BrevAccount) async {}
}
