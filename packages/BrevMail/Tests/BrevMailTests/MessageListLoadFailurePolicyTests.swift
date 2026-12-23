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
import Foundation
import Testing

/// Drafts that the server refuses to list, for example because the sign-in has expired.
@Suite("Drafts beside a load error")
struct MessageListLoadFailurePolicyTests {
    private static let drafts = Folder(id: "Drafts", name: "Drafts", role: .drafts)
    private static let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
    private static let source = MailSourceID(accountID: "a", mailboxID: "a")

    private static func header(_ id: String, onlyHere: Bool = false) -> MessageHeader {
        var header = MessageHeader(
            id: id, threadID: id, folderID: drafts.id, from: Correspondent(name: "Me", email: "me@example.org"),
            subject: "Subject \(id)", snippet: "", date: Date(timeIntervalSince1970: 1_718_000_100)
        )
        header.isOnlyOnThisDevice = onlyHere
        return header
    }

    private static let local = header("local", onlyHere: true)
    private static let server = header("server")

    @Test("only Drafts shows what this device has saved, and an account without a cache shows nothing")
    func savedDrafts() async {
        let backend = MockBackend()
        backend.cachedMessageHeadersHandler = { _, _ in [Self.local, Self.server] }
        #expect(await MessageListLoadFailurePolicy.savedDrafts(
            in: Self.drafts, sourceID: Self.source, backend: backend
        ) == [Self.local, Self.server])
        #expect(await MessageListLoadFailurePolicy.savedDrafts(
            in: Self.inbox, sourceID: Self.source, backend: backend
        ).isEmpty)
        backend.cachedMessageHeadersHandler = { _, _ in throw MailBackendError.notConnected }
        #expect(await MessageListLoadFailurePolicy.savedDrafts(
            in: Self.drafts, sourceID: Self.source, backend: backend
        ).isEmpty)
    }

    @Test("a first load shows every saved draft, and a loaded list only gains drafts that exist nowhere else")
    func rows() {
        let older = Self.header("older")
        #expect(MessageListLoadFailurePolicy.rows(loaded: [], savedDrafts: [Self.local, Self.server]) == [
            Self.local,
            Self.server
        ])
        #expect(MessageListLoadFailurePolicy.rows(
            loaded: [Self.server], savedDrafts: [Self.local, Self.server, older]
        ) == [Self.local, Self.server])
        #expect(MessageListLoadFailurePolicy.rows(loaded: [Self.local], savedDrafts: [Self.local]) == [Self.local])
        #expect(MessageListLoadFailurePolicy.rows(loaded: [], savedDrafts: []).isEmpty)
    }
}
