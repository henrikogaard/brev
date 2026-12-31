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

@Suite("IMAP folder paging")
struct IMAPFolderPagingTests {
    private static func page(
        _ client: IMAPSessionClient,
        before token: String? = nil,
        limit: Int = 50,
        folder: String = "INBOX",
        credential: MailAccountCredential = FakeIMAPServer.credential()
    ) async throws -> IMAPMessageListingPage {
        try await client.loginAndListMessages(
            configuration: FakeIMAPServer.configuration, credential: credential,
            folderPath: folder, pageToken: token, limit: limit
        )
    }

    @Test("older pages do not download the list of the whole folder again")
    func olderPagesReuseTheList() async throws {
        let server = FakeIMAPServer(uids: Array(1 ... 100_000))
        let client = server.makeClient()
        var page = try await Self.page(client)
        let firstPageBytes = server.bytesSent
        var seen = page.messages.map(\.uid)
        for _ in 0 ..< 4 {
            page = try await Self.page(client, before: page.nextPageToken)
            seen += page.messages.map(\.uid)
        }

        #expect(seen.sorted() == Array(99751 ... 100_000))
        #expect(page.nextPageToken == "before:99751")
        #expect(server.commands.filter { $0.hasPrefix("UID SEARCH") } == ["UID SEARCH ALL"])
        // The list is about 590 KB. Four pages of messages are far smaller.
        #expect(firstPageBytes > 500_000)
        #expect(server.bytesSent - firstPageBytes < 100_000)
    }

    @Test("a first page is always new, and pages after it follow the new list")
    func firstPageIsFresh() async throws {
        let server = FakeIMAPServer(uids: Array(1 ... 10))
        let client = server.makeClient()
        _ = try await Self.page(client, limit: 3)
        server.update { $0.uids += [11, 12] }

        let first = try await Self.page(client, limit: 3)
        let second = try await Self.page(client, before: first.nextPageToken, limit: 3)

        #expect(first.messages.map(\.uid).sorted() == [10, 11, 12])
        #expect(second.messages.map(\.uid).sorted() == [7, 8, 9])
        #expect(server.commands.filter { $0.hasPrefix("UID SEARCH") }.count == 2)
    }

    @Test("a page with deleted messages still leads to the older ones")
    func deletedMessagesKeepTheToken() async throws {
        let server = FakeIMAPServer(uids: Array(1 ... 12))
        let client = server.makeClient()
        let first = try await Self.page(client, limit: 3)
        server.update { $0.uids.removeAll { [7, 9].contains($0) } }

        let second = try await Self.page(client, before: first.nextPageToken, limit: 3)
        let third = try await Self.page(client, before: second.nextPageToken, limit: 3)

        #expect(second.messages.map(\.uid) == [8])
        #expect(second.nextPageToken == "before:7")
        #expect(third.messages.map(\.uid).sorted() == [4, 5, 6])
    }

    @Test("a page where every message was deleted is asked for again")
    func fullyDeletedPageIsReplaced() async throws {
        let server = FakeIMAPServer(uids: Array(1 ... 12))
        let client = server.makeClient()
        let first = try await Self.page(client, limit: 3)
        server.update { $0.uids.removeAll { (7 ... 9).contains($0) } }

        let second = try await Self.page(client, before: first.nextPageToken, limit: 3)

        #expect(second.messages.map(\.uid).sorted() == [4, 5, 6])
        #expect(second.nextPageToken == "before:4")
        #expect(server.commands.filter { $0.hasPrefix("UID SEARCH") } == ["UID SEARCH ALL", "UID SEARCH UID 1:9"])
    }

    @Test("sparse UIDs give full pages down to the oldest message")
    func sparseUIDs() async throws {
        let uids = [3, 900, 901, 45000, 2_000_000, 4_294_967_295]
        let server = FakeIMAPServer(uids: uids)
        let client = server.makeClient()
        var token: String?
        var pages: [[Int]] = []
        repeat {
            let page = try await Self.page(client, before: token, limit: 2)
            pages.append(page.messages.map(\.uid).sorted())
            token = page.nextPageToken
        } while token != nil

        #expect(pages == [[2_000_000, 4_294_967_295], [901, 45000], [3, 900]])
    }

    @Test("a saved token without a list searches only below it")
    func tokenWithoutList() async throws {
        let server = FakeIMAPServer(uids: Array(1 ... 20))
        let client = server.makeClient()

        let page = try await Self.page(client, before: "before:11", limit: 3)
        let next = try await Self.page(client, before: page.nextPageToken, limit: 3)
        let end = try await Self.page(client, before: "before:1", limit: 3)

        #expect(page.messages.map(\.uid).sorted() == [8, 9, 10])
        #expect(next.messages.map(\.uid).sorted() == [5, 6, 7])
        #expect(end.messages.isEmpty && end.nextPageToken == nil)
        #expect(server.commands.filter { $0.hasPrefix("UID SEARCH") } == ["UID SEARCH UID 1:10"])
        await #expect(throws: IMAPClientError.malformedResponse("Invalid IMAP page token: page-2")) {
            try await Self.page(client, before: "page-2")
        }
    }

    @Test("a token above the saved list does not hide newer mail")
    func tokenAboveList() async throws {
        let server = FakeIMAPServer(uids: Array(1 ... 10))
        let client = server.makeClient()
        _ = try await Self.page(client, limit: 3)
        server.update { $0.uids.append(15) }

        let page = try await Self.page(client, before: "before:16", limit: 1)

        #expect(page.messages.map(\.uid) == [15])
    }

    @Test("the list survives a new token for the account, but not another mailbox or UIDVALIDITY")
    func listBelongsToOneMailbox() async throws {
        let server = FakeIMAPServer(uids: Array(1 ... 20))
        let client = server.makeClient()
        func searches() -> Int { server.commands.filter { $0.hasPrefix("UID SEARCH") }.count }

        _ = try await Self.page(client, limit: 3)
        _ = try await Self.page(client, before: "before:18", limit: 3, credential: FakeIMAPServer.credential(secret: "new"))
        #expect(searches() == 1)

        let other = FakeIMAPServer.credential(username: "other@example.org")
        _ = try await Self.page(client, before: "before:18", limit: 3, credential: other)
        #expect(searches() == 2)

        // The next sign-in selects the folder again and sees that its UIDs were reassigned.
        server.update { $0 = FakeIMAPServer.Folder(uids: Array(1 ... 5), uidValidity: 8) }
        let changed = FakeIMAPServer.credential(username: "other@example.org", secret: "new")
        let page = try await Self.page(client, before: "before:18", limit: 3, credential: changed)
        #expect(page.messages.map(\.uid).sorted() == [3, 4, 5])
        #expect(page.uidValidity == 8)
        #expect(searches() == 3)
    }

    @Test("a search keeps its own list")
    func searchPages() async throws {
        let server = FakeIMAPServer(uids: Array(1 ... 9))
        let client = server.makeClient()
        let query = SearchQuery(subject: "Mail", execution: .serverOnly)
        func search(_ token: String?) async throws -> IMAPMessageListingPage {
            try await client.loginAndSearchMessagePage(
                configuration: FakeIMAPServer.configuration, credential: FakeIMAPServer.credential(),
                folderPath: "INBOX", query: query, pageToken: token, limit: 4
            )
        }
        let first = try await search(nil)
        _ = try await Self.page(client, limit: 2)
        let second = try await search(first.nextPageToken)
        _ = try await search("before:12")

        #expect(second.messages.map(\.uid).sorted() == [2, 3, 4, 5])
        #expect(server.commands.filter { $0.hasPrefix("UID SEARCH") } == [
            "UID SEARCH SUBJECT \"Mail\"", "UID SEARCH ALL", "UID SEARCH UID 1:11 SUBJECT \"Mail\"",
        ])
    }

    @Test("the saved lists are bounded in number and size, oldest first")
    func cacheBounds() {
        func key(_ folder: String) -> IMAPUIDSnapshotCache.Key {
            IMAPUIDSnapshotCache.Key(folderPath: folder, uidValidity: 1, criteria: [.atom("ALL")])
        }
        var cache = IMAPUIDSnapshotCache(maximumEntryCount: 2, maximumUIDCount: 10)
        cache.store(Array(1 ... 4), below: nil, for: key("A"))
        cache.store(Array(1 ... 4), below: nil, for: key("B"))
        #expect(cache.page(for: key("A"), before: 5, limit: 2) == .init(uids: [3, 4], hasOlder: true))
        cache.store([1], below: nil, for: key("C"))
        #expect(cache.page(for: key("B"), before: 5, limit: 2) == nil)
        cache.store(Array(1 ... 7), below: nil, for: key("D"))
        #expect(cache.page(for: key("A"), before: 5, limit: 2) == nil)
        #expect(cache.page(for: key("C"), before: 2, limit: 2) == .init(uids: [1], hasOlder: false))
        cache.store(Array(1 ... 11), below: nil, for: key("E"))
        #expect(cache.page(for: key("E"), before: 5, limit: 2) == nil)
        #expect(cache.page(for: key("D"), before: 1, limit: 2) == .init(uids: [], hasOlder: false))
    }
}
