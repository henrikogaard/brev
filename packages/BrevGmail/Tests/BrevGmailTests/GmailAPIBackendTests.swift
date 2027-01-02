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
@testable import BrevGmail
import Foundation
import SQLite3
import Testing

@Suite("Gmail API read backend")
struct GmailAPIBackendTests {
    @Test("explicit MIME disposition takes precedence over Content-ID for cached PDFs")
    func pdfDisposition() async throws {
        let parts = [
            GmailMessagePart(partID: "1", mimeType: "application/pdf", filename: "inline.pdf",
                             headers: [.init(name: "content-disposition", value: "Inline; filename=inline.pdf")]),
            GmailMessagePart(partID: "2", mimeType: "application/pdf", filename: "attached.pdf",
                             headers: [.init(name: "Content-Disposition", value: "attachment; filename=attached.pdf"),
                                       .init(name: "Content-ID", value: "<attached>")]),
        ]
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "report", threadID: "t", labels: ["INBOX"], payload: GmailMessagePart(parts: parts)),
        ]))
        let transport = StubGmailTransport()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        let rows = await backend.cachedAttachmentMessages(in: [Folder(id: "INBOX", name: "Inbox", role: .inbox)])
        let attachments = try #require(rows.first?.body.attachments)
        #expect(attachments.filter(\.isInline).map(\.name) == ["inline.pdf"])
        #expect(attachments.filter { !$0.isInline }.map(\.name) == ["attached.pdf"])
        #expect(attachments.last?.contentID == "attached")
        #expect(await transport.networkCalls == 0)
    }

    @Test("CID-referenced images inside multipart/related stay inline even when marked attachment")
    func relatedImageWithAttachmentDispositionStaysInline() async throws {
        let related = GmailMessagePart(
            mimeType: "multipart/related",
            parts: [
                GmailMessagePart(partID: "1", mimeType: "text/html"),
                GmailMessagePart(
                    partID: "2",
                    mimeType: "image/png",
                    filename: "logo.png",
                    headers: [
                        .init(name: "Content-Disposition", value: "attachment; filename=logo.png"),
                        .init(name: "Content-ID", value: "<logo>")
                    ]
                ),
                GmailMessagePart(
                    partID: "3",
                    mimeType: "application/pdf",
                    filename: "invoice.pdf",
                    headers: [
                        .init(name: "Content-Disposition", value: "attachment; filename=invoice.pdf"),
                        .init(name: "Content-ID", value: "<invoice>")
                    ]
                ),
            ]
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "cid-msg", threadID: "t-cid", labels: ["INBOX"], payload: related),
        ]))
        let transport = StubGmailTransport()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        let rows = await backend.cachedAttachmentMessages(in: [Folder(id: "INBOX", name: "Inbox", role: .inbox)])
        let attachments = try #require(rows.first?.body.attachments)
        #expect(attachments.filter(\.isInline).map(\.name) == ["logo.png"])
        #expect(attachments.filter { !$0.isInline }.map(\.name) == ["invoice.pdf"])
        #expect(await transport.networkCalls == 0)
    }

    @Test("unnamed inline CID image parts are captured and downloadable from inline data or attachment ID")
    func unnamedInlineCIDImagesAreCapturedAndDownloadable() async throws {
        let inlinePNG = Data([0x89, 0x50, 0x4E, 0x47])
        let html = #"<p><img src="cid:inline-data@example.com"><img src="cid:remote-att@example.com"></p>"#
        let payload = GmailMessagePart(
            mimeType: "multipart/related",
            parts: [
                GmailMessagePart(
                    partID: "0",
                    mimeType: "text/html",
                    body: .init(size: html.utf8.count, data: Self.base64URL(html))
                ),
                GmailMessagePart(
                    mimeType: "image/png",
                    headers: [.init(name: "Content-ID", value: " <inline-data@example.com> ")],
                    body: .init(size: inlinePNG.count, data: Self.base64URL(inlinePNG))
                ),
                GmailMessagePart(
                    partID: "2",
                    mimeType: "image/jpeg",
                    headers: [.init(name: "Content-ID", value: "<remote-att@example.com>")],
                    body: .init(size: 2, attachmentID: "provider-cid-2")
                ),
                GmailMessagePart(
                    partID: "3",
                    mimeType: "image/png",
                    headers: [.init(name: "Content-ID", value: "<empty-body@example.com>")],
                    body: .init(size: 0)
                ),
            ]
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "unnamed-cid", threadID: "t-unnamed", labels: ["INBOX"], payload: payload),
        ]))
        let transport = StubGmailTransport()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()

        let body = try await backend.body(for: "unnamed-cid")
        #expect(body.attachments.count == 2)
        #expect(payload.cachedAttachmentIDs(messageID: "unnamed-cid") == body.attachments.map(\.id))

        let inlineAttachment = try #require(body.attachments.first { $0.contentID == "inline-data@example.com" })
        #expect(inlineAttachment.name == "inline-image.png")
        #expect(inlineAttachment.isInline == true)
        #expect(inlineAttachment.mimeType == "image/png")
        #expect(try await backend.downloadAttachment(inlineAttachment) == inlinePNG)
        #expect(await transport.attachmentRequestCount() == 0)

        let remoteAttachment = try #require(body.attachments.first { $0.contentID == "remote-att@example.com" })
        #expect(remoteAttachment.name == "inline-image.jpg")
        #expect(remoteAttachment.isInline == true)
        #expect(remoteAttachment.mimeType == "image/jpeg")
        #expect(try await backend.downloadAttachment(remoteAttachment) == Data("Hi".utf8))
        #expect(await transport.attachmentRequestCount() == 1)
    }

    @Test("cached attachment enumeration reads only the requested label without fetching bodies")
    func cachedAttachmentsStayLocal() async throws {
        let store = InMemoryGmailAccountStore()
        let payload = GmailMessagePart(mimeType: "application/pdf", filename: "notes.pdf")
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "hit", threadID: "one", labels: ["INBOX"], payload: payload),
            Self.message(id: "elsewhere", threadID: "two", labels: ["TRASH"], payload: payload),
            Self.message(id: "unloaded", threadID: "three", labels: ["INBOX"]),
        ]))
        let transport = StubGmailTransport()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        let folders = [Folder(id: "INBOX", name: "Inbox", role: .inbox)]
        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        let matches = await backend.cachedAttachmentMessages(in: folders, sourceID: source)
        #expect(matches.map(\.header.id) == ["hit"])
        #expect(matches.first?.body.attachments.first?.name == "notes.pdf")
        var streamed: [String] = []
        await backend.visitCachedAttachmentMessages(in: folders, sourceID: source) { streamed.append($0.header.id) }
        await backend.visitCachedAttachmentMessages(in: folders, sourceID: .init(accountID: "b", mailboxID: "b")) {
            streamed.append($0.header.id)
        }
        #expect(streamed == ["hit"])
        #expect(await transport.networkCalls == 0)
    }

    @Test("cached Gmail PDF MIME parts without names retain their independent attachment IDs")
    func unnamedPDFParts() async throws {
        let parts = [
            GmailMessagePart(partID: "1", mimeType: "application/pdf", filename: "", body: .init(attachmentID: "att")),
            GmailMessagePart(mimeType: "APPLICATION/PDF", body: .init(attachmentID: "second")),
            GmailMessagePart(mimeType: "text/plain"),
        ]
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "report", threadID: "t", labels: ["INBOX"], payload: GmailMessagePart(parts: parts)),
        ]))
        let transport = StubGmailTransport()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        let rows = await backend.cachedAttachmentMessages(in: [Folder(id: "INBOX", name: "Inbox", role: .inbox)])
        let row = try #require(rows.first)
        #expect(row.header.hasAttachments)
        #expect(row.body.attachments.map(\.id) == ["gmail-attachment:report:1", "gmail-attachment:report:second"])
        #expect(row.body.attachments.map(\.resource) == ["report|att", "report|second"])
        #expect(await transport.networkCalls == 0)
    }

    @Test("cached header point lookup respects label membership without network access")
    func cachedHeaderPointLookup() async throws {
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "selected", threadID: "thread", labels: ["INBOX"]),
            Self.message(id: "trashed", threadID: "other", labels: ["TRASH"])
        ]))
        let transport = StubGmailTransport()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        let provider = try #require(backend.extensionService(CachedMessageHeaderProviding.self))
        #expect(backend.extendedCapabilities.contains([.cachedMessageHeaders, .foldersAreLabels]))
        #expect(await provider.cachedMessageHeader(messageID: "selected", folderID: "INBOX")?.id == "selected")
        #expect(await provider.cachedMessageHeader(messageID: "selected", folderID: "ALL_MAIL")?.folderID == "ALL_MAIL")
        #expect(await provider.cachedMessageHeader(messageID: "selected", folderID: "SENT") == nil)
        #expect(await provider.cachedMessageHeader(messageID: "trashed", folderID: "ALL_MAIL") == nil)
        #expect(await provider.cachedMessageHeader(messageID: "missing", folderID: "INBOX") == nil)
        #expect(await transport.networkCalls == 0)
    }

    @Test("a preview shows the characters Gmail has escaped")
    func previewIsReadable() async throws {
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(
                id: "quoted", threadID: "quoted", labels: ["INBOX"],
                snippet: "She said &quot;tea &amp; cake&quot; isn&#39;t &lt;enough&gt;"
            )
        ]))
        let backend = GmailAPIBackend(account: Self.account, transport: StubGmailTransport(), store: store)
        let provider = try #require(backend.extensionService(CachedMessageHeaderProviding.self))
        let header = await provider.cachedMessageHeader(messageID: "quoted", folderID: "INBOX")
        #expect(header?.snippet == "She said \"tea & cake\" isn't <enough>")
    }

    @Test("cached Gmail conversations include other folders and retain an uncached selected anchor")
    func cachedConversationUsesNativeThread() async throws {
        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        let anchor = ConversationMember(
            sourceID: source,
            header: MessageHeader(
                id: "selected",
                threadID: "thread",
                folderID: "INBOX",
                from: Correspondent(email: "sender@example.org"),
                to: [],
                subject: "Topic",
                snippet: "",
                date: Date()
            ),
            folderGeneration: 7
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "sent", threadID: "thread", labels: ["UNREAD", "SENT"]),
            Self.message(id: "archive", threadID: "thread", labels: ["projects"]),
            Self.message(id: "trash", threadID: "thread", labels: ["TRASH"]),
            Self.message(id: "unrelated", threadID: "other", labels: ["INBOX"])
        ]))
        try await store.apply(GmailStoreDelta(accountID: Self.account.id, upsertedLabels: [
            GmailLabel(id: "UNREAD", name: "Unread"), GmailLabel(id: "SENT", name: "Sent"), GmailLabel(
                id: "projects",
                name: "Projects",
                type: "user"
            ), GmailLabel(
                id: "TRASH",
                name: "Trash"
            )
        ]))
        let transport = StubGmailTransport()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        #expect(backend.extendedCapabilities.contains(.cachedConversations))
        let provider = try #require(backend.extensionService(CachedConversationProviding.self))
        let snapshot = try await provider.cachedConversation(around: anchor, includeSpamAndTrash: false)
        #expect(Set(snapshot.members.map { $0.header.id }) == ["selected", "sent", "archive"])
        #expect(snapshot.anchor == anchor.location)
        #expect(snapshot.members.first { $0.header.id == "sent" }?.location.folderID == "SENT")
        #expect(snapshot.members.first { $0.header.id == "archive" }?.location.folderID == "projects")
        #expect(snapshot.coverage == .cached)
        let includingTrash = try await provider.cachedConversation(around: anchor, includeSpamAndTrash: true)
        #expect(includingTrash.members.count == 4)
        #expect(await transport.networkCalls == 0)
        #expect(backend.extensionService(RelatedConversationLoading.self) == nil)
        try await store.apply(GmailStoreDelta(accountID: Self.account.id, upsertedMessages: [
            Self.message(id: "selected", threadID: "thread", labels: ["UNREAD", "SENT"])
        ]))
        let moved = try await provider.cachedConversation(around: anchor, includeSpamAndTrash: false)
        #expect(moved.anchor.folderID == "SENT")
        #expect(moved.anchor.messageID == anchor.header.id)
        #expect(moved.members.first { $0.header.id == "selected" }?.header.subject == "Topic")
        try await store.apply(GmailStoreDelta(accountID: Self.account.id, upsertedMessages: [
            Self.message(id: "selected", threadID: "thread", labels: ["UNREAD", "INBOX", "projects"]),
            Self.message(id: "sent", threadID: "thread", labels: ["SENT", "projects"])
        ]))
        let projectAnchor = ConversationMember(sourceID: source,
                                               header: anchor.header.withIdentity(anchor.header.id, folderID: "projects"))
        let project = try await provider.cachedConversation(around: projectAnchor, includeSpamAndTrash: false)
        #expect(project.anchor.folderID == "projects")
        #expect(project.members.first { $0.header.id == "sent" }?.location.folderID == "projects")
        #expect(await transport.networkCalls == 0)
    }

    @Test("related loading needs consent, then resolves the native thread metadata-only")
    func relatedConversationLoadsThreadMetadataOnly() async throws {
        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "selected", threadID: "thread", labels: ["INBOX"])
        ]))
        let transport = StubGmailTransport()
        await transport.setThreadResult(GmailThread(id: "thread", historyID: "9", messages: [
            Self.message(id: "selected", threadID: "thread", labels: ["INBOX"]),
            Self.message(
                id: "sent", threadID: "thread", labels: ["SENT"],
                payload: GmailMessagePart(headers: [
                    GmailMessageHeader(name: "Subject", value: "Re: Topic"),
                    GmailMessageHeader(name: "From", value: "henrik@example.work"),
                    GmailMessageHeader(name: "Message-ID", value: "<sent-1@example.org>"),
                    GmailMessageHeader(name: "References", value: "<root@example.org>")
                ])
            ),
            Self.message(id: "spam", threadID: "thread", labels: ["SPAM"])
        ]))
        let consent = StubGmailRelatedConsent(consented: false)
        let backend = GmailAPIBackend(
            account: Self.account, transport: transport, store: store,
            relatedConversationConsent: consent
        )
        try await backend.connect()
        #expect(backend.extendedCapabilities.contains(.relatedConversationLoading))
        let provider = try #require(backend.extensionService(RelatedConversationLoading.self))
        let anchor = ConversationMember(
            sourceID: source,
            header: MessageHeader(
                id: "selected", threadID: "thread", folderID: "INBOX",
                from: Correspondent(email: "sender@example.org"), to: [],
                subject: "Topic", snippet: "", date: Date()
            )
        )

        // Without consent the remote path never runs.
        await #expect(throws: ConversationLookupError.self) {
            _ = try await provider.loadRelatedConversation(
                around: anchor, includeSpamAndTrash: false, continuation: nil
            ) { _ in }
        }
        #expect(await transport.threadRequests.isEmpty)

        await consent.setConsented(true)
        let updates = GmailConversationCoverageCollector()
        let snapshot = try await provider.loadRelatedConversation(
            around: anchor, includeSpamAndTrash: false, continuation: nil
        ) { update in
            await updates.append(update.coverage)
        }

        #expect(snapshot.coverage == .completeForScope)
        #expect(Set(snapshot.members.map(\.header.id)) == ["selected", "sent"])
        // The selected message keeps its anchor identity and folder context.
        #expect(snapshot.anchor == anchor.location)
        #expect(snapshot.members.first { $0.header.id == "selected" }?.header.folderID == "INBOX")
        #expect(snapshot.members.first { $0.header.id == "sent" }?.header.folderID == "SENT")
        #expect(snapshot.excludedFolderIDs == ["SPAM", "TRASH"])
        let threadRequests = await transport.threadRequests
        #expect(threadRequests.count == 1)
        #expect(threadRequests.first?.threadID == "thread")
        #expect(threadRequests.first?.metadataHeaders.contains("References") == true)
        #expect(await transport.fullMessageRequestCount() == 0)
        #expect(await updates.values.last == .completeForScope)
        // Discovered metadata is persisted through the provider-owned store.
        #expect(try await store.message(accountID: Self.account.id, messageID: "sent") != nil)
    }

    @Test("related loading stays absent without a consent boundary")
    func relatedConversationLoadingUnadvertisedWithoutConsent() async throws {
        let transport = StubGmailTransport()
        let store = InMemoryGmailAccountStore()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        #expect(!backend.extendedCapabilities.contains(.relatedConversationLoading))
        #expect(backend.extensionService(RelatedConversationLoading.self) == nil)
    }

    @Test("saved views enumerate secondary label membership without fetching messages")
    func savedViewUsesCachedLabelMembership() async throws {
        let transport = StubGmailTransport()
        let store = InMemoryGmailAccountStore()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress),
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system"),
                     GmailLabel(id: "projects", name: "Projects", type: "user")],
            messages: [Self.message(id: "both", threadID: "thread", labels: ["INBOX", "projects"])]
        ))
        await transport.failListings()
        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        let results = try await backend.cachedMessageHeaders(
            in: Folder(id: "projects", name: "Projects", role: .custom), sourceID: source
        )
        #expect(results.map(\.id) == ["both"])
        #expect(results.first?.folderID == "projects")
        #expect(await transport.fullMessageRequestCount() == 0)
        await #expect(throws: MailBackendError.self) {
            try await backend.cachedMessageHeaders(in: Folder(id: "projects", name: "Projects", role: .custom),
                                                   sourceID: MailSourceID(accountID: Self.account.id, mailboxID: "other"))
        }
    }

    @Test("GmailAPIBackend exposes BoundedCachedHeaderProviding with limit, since, and ALL_MAIL Trash/Spam exclusion")
    func boundedCachedHeaderProvidingWorksForLabelsAndAllMail() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-backend-bounded-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sqliteStore = try SQLiteGmailAccountStore(databaseURL: directory.appendingPathComponent("mail.sqlite"))
        let memoryStore = InMemoryGmailAccountStore()

        let baseSeconds: Double = 1_800_000_000
        func ms(_ hoursOffset: Int) -> String {
            String(Int64((baseSeconds + Double(hoursOffset * 3600)) * 1000))
        }

        let snapshot = GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress),
            labels: [
                GmailLabel(id: "INBOX", name: "Inbox", type: "system"),
                GmailLabel(id: "projects", name: "Projects", type: "user"),
                GmailLabel(id: "TRASH", name: "Trash", type: "system"),
                GmailLabel(id: "SPAM", name: "Spam", type: "system")
            ],
            messages: [
                Self.message(id: "m1", threadID: "t1", labels: ["INBOX"], internalDate: ms(1)),
                Self.message(id: "m2", threadID: "t2", labels: ["INBOX"], internalDate: ms(2)),
                Self.message(id: "m3", threadID: "t3", labels: ["INBOX", "projects"], internalDate: ms(3)),
                Self.message(id: "m4", threadID: "t4", labels: ["INBOX"], internalDate: ms(4)),
                Self.message(id: "m5", threadID: "t5", labels: ["projects"], internalDate: ms(5)),
                Self.message(id: "m6-trash", threadID: "t6", labels: ["TRASH"], internalDate: ms(6)),
                Self.message(id: "m7-spam", threadID: "t7", labels: ["SPAM"], internalDate: ms(7))
            ]
        )
        try await sqliteStore.replaceSnapshot(snapshot)
        try await memoryStore.replaceSnapshot(snapshot)

        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let projects = Folder(id: "projects", name: "Projects", role: .custom)
        let allMail = Folder(id: "ALL_MAIL", name: "All Mail", role: .allMail)
        let cutoff = Date(timeIntervalSince1970: baseSeconds + Double(3 * 3600))

        for store in [sqliteStore as any GmailAccountStore, memoryStore as any GmailAccountStore] {
            let transport = StubGmailTransport()
            let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
            let bounded = try #require(backend.extensionService(BoundedCachedHeaderProviding.self))

            let topTwoInbox = try await bounded.cachedMessageHeaders(in: inbox, sourceID: source, limit: 2)
            #expect(topTwoInbox.map(\.id) == ["m4", "m3"])
            #expect(topTwoInbox.allSatisfy { $0.folderID == "INBOX" })

            let recentInbox = try await bounded.cachedMessageHeaders(
                in: inbox,
                sourceID: source,
                limit: 10,
                since: cutoff
            )
            #expect(recentInbox.map(\.id) == ["m4", "m3"])

            let recentProjects = try await bounded.cachedMessageHeaders(
                in: projects,
                sourceID: source,
                limit: 1,
                since: cutoff
            )
            #expect(recentProjects.map(\.id) == ["m5"])

            let topThreeAllMail = try await bounded.cachedMessageHeaders(in: allMail, sourceID: source, limit: 3)
            #expect(topThreeAllMail.map(\.id) == ["m5", "m4", "m3"])
            #expect(topThreeAllMail.allSatisfy { $0.folderID == "ALL_MAIL" })

            let recentAllMail = try await bounded.cachedMessageHeaders(
                in: allMail,
                sourceID: source,
                limit: 10,
                since: cutoff
            )
            #expect(recentAllMail.map(\.id) == ["m5", "m4", "m3"])

            let zeroLimit = try await bounded.cachedMessageHeaders(in: inbox, sourceID: source, limit: 0)
            #expect(zeroLimit.isEmpty)

            let negativeLimit = try await bounded.cachedMessageHeaders(in: allMail, sourceID: source, limit: -1)
            #expect(negativeLimit.isEmpty)

            await #expect(throws: MailBackendError.self) {
                _ = try await bounded.cachedMessageHeaders(
                    in: inbox,
                    sourceID: MailSourceID(accountID: Self.account.id, mailboxID: "other"),
                    limit: 5
                )
            }

            #expect(await transport.networkCalls == 0)
        }
    }

    @Test(
        "BoundedCachedHeaderProviding applies limit and since against projected RFC 2822 Date when it differs from internalDate"
    )
    func boundedCachedHeaderProvidingUsesProjectedRFC2822Date() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-backend-rfc2822-bounded-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sqliteURL = directory.appendingPathComponent("mail.sqlite")
        let sqliteStore = try SQLiteGmailAccountStore(databaseURL: sqliteURL)
        let memoryStore = InMemoryGmailAccountStore()

        // Mon, 01 Jun 2026 12:00:00 +0000 = 1780315200
        let rfc2822Old = "Mon, 01 Jun 2026 08:00:00 +0000"
        let rfc2822New = "Mon, 01 Jun 2026 16:00:00 +0000"
        let cutoff = GmailMessageDateOrdering.parseDate(
            "Mon, 01 Jun 2026 12:00:00 +0000",
            internalDate: nil
        )

        // `staleHeader` arrived late (newer internalDate) but its RFC 2822 Date is BEFORE cutoff.
        let staleHeader = GmailMessage(
            id: "stale-header",
            threadID: "t-stale",
            labelIDs: ["INBOX"],
            internalDate: "1780336800000", // 18:00 UTC
            payload: GmailMessagePart(headers: [
                GmailMessageHeader(name: "From", value: "Alice <alice@example.com>"),
                GmailMessageHeader(name: "Subject", value: "Old RFC Date"),
                GmailMessageHeader(name: "Date", value: rfc2822Old)
            ])
        )
        // `freshHeader` has an older internalDate (06:00 UTC) but its RFC 2822 Date is AFTER cutoff (16:00 UTC).
        let freshHeader = GmailMessage(
            id: "fresh-header",
            threadID: "t-fresh",
            labelIDs: ["INBOX"],
            internalDate: "1780293600000", // 06:00 UTC
            payload: GmailMessagePart(headers: [
                GmailMessageHeader(name: "From", value: "Bob <bob@example.com>"),
                GmailMessageHeader(name: "Subject", value: "New RFC Date"),
                GmailMessageHeader(name: "Date", value: rfc2822New)
            ])
        )
        let snapshot = GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress),
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            messages: [staleHeader, freshHeader]
        )
        try await sqliteStore.replaceSnapshot(snapshot)
        try await memoryStore.replaceSnapshot(snapshot)

        // Also simulate upgrading a v6 database with NULL `header_date` to verify migration backfill.
        var rawDB: OpaquePointer?
        #expect(sqlite3_open(sqliteURL.path, &rawDB) == SQLITE_OK)
        #expect(sqlite3_exec(rawDB, "UPDATE gmail_messages SET header_date = NULL; PRAGMA user_version = 6;", nil, nil, nil) ==
            SQLITE_OK)
        sqlite3_close(rawDB)
        let migratedSQLiteStore = try SQLiteGmailAccountStore(databaseURL: sqliteURL)

        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let allMail = Folder(id: "ALL_MAIL", name: "All Mail", role: .allMail)

        for store in [migratedSQLiteStore as any GmailAccountStore, memoryStore as any GmailAccountStore] {
            let backend = GmailAPIBackend(account: Self.account, transport: StubGmailTransport(), store: store)
            let bounded = try #require(backend.extensionService(BoundedCachedHeaderProviding.self))

            let topOne = try await bounded.cachedMessageHeaders(in: inbox, sourceID: source, limit: 1)
            #expect(topOne.map(\.id) == ["fresh-header"])

            let sinceCutoffInbox = try await bounded.cachedMessageHeaders(in: inbox, sourceID: source, limit: 10, since: cutoff)
            #expect(sinceCutoffInbox.map(\.id) == ["fresh-header"])
            #expect(sinceCutoffInbox.allSatisfy { $0.date >= cutoff })

            let sinceCutoffAllMail = try await bounded.cachedMessageHeaders(
                in: allMail,
                sourceID: source,
                limit: 10,
                since: cutoff
            )
            #expect(sinceCutoffAllMail.map(\.id) == ["fresh-header"])
            #expect(sinceCutoffAllMail.allSatisfy { $0.date >= cutoff })
        }
    }

    @Test("cached folder pagination returns every row once across multiple pages")
    func cachedPaginationDoesNotApplyOffsetTwice() async throws {
        let transport = StubGmailTransport(labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")])
        let store = InMemoryGmailAccountStore()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        let messages = (0 ..< 120).map { Self.message(id: String(format: "m%03d", $0), threadID: "thread", labels: ["INBOX"]) }
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, lastFullSyncAt: Date()),
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            messages: messages
        ))
        await transport.failListings()
        let folder = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let first = try await backend.messages(in: folder, pageToken: nil)
        let second = try await backend.messages(in: folder, pageToken: first.nextPageToken)
        let third = try await backend.messages(in: folder, pageToken: second.nextPageToken)
        #expect(first.headers.count == 50)
        #expect(second.headers.count == 50)
        #expect(third.headers.count == 20)
        #expect((first.headers + second.headers + third.headers).map(\.id) == messages.map(\.id))
        #expect(third.nextPageToken != nil) // No per-folder proof that the snapshot covered the full inbox.
    }

    @Test("a label absent from the initial 250-message snapshot fetches its older messages on demand")
    func sparseLabelAfterWarmStart() async throws {
        let labels = [GmailLabel(id: "projects", name: "Projects", type: "user")]
        let old = Self.message(id: "old", threadID: "t", labels: ["projects"])
        let transport = StubGmailTransport(
            labels: labels,
            pages: [GmailMessagePage(messages: [.init(id: old.id)])],
            messages: [old]
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(
                accountID: Self.account.id, emailAddress: Self.account.emailAddress, historyID: "123", lastFullSyncAt: Date()
            ),
            labels: labels,
            messages: (0 ..< 250).map { Self.message(id: "m\($0)", threadID: "t", labels: ["INBOX"]) }
        ))
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        await backend.initialSyncSettled()
        let folder = Folder(id: "projects", name: "Projects", role: .custom)
        let availability = try #require(backend.extensionService(MailboxAvailabilityProviding.self))
        #expect(availability.hasIncompleteCache(in: folder))
        let page = try await backend.messages(in: folder, pageToken: nil)
        #expect(page.headers.map(\.id) == ["old"])
        #expect(page.nextPageToken == nil)
        #expect(await transport.requestedLabelID == "projects")
        #expect(!availability.hasIncompleteCache(in: folder))
        #expect(availability.hasIncompleteCache(in: Folder(id: "INBOX", name: "Inbox", role: .inbox)))
    }

    @Test("a newly assigned label refreshes metadata already cached through another label")
    func cachedMessageGainsLabel() async throws {
        let labels = [GmailLabel(id: "projects", name: "Projects", type: "user")]
        let transport = StubGmailTransport(
            labels: labels,
            pages: [GmailMessagePage(messages: [.init(id: "m")])],
            messages: [Self.message(id: "m", threadID: "t", labels: ["INBOX", "projects"])]
        )
        let store = InMemoryGmailAccountStore()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "m", threadID: "t", labels: ["INBOX"]),
        ]))
        let folder = Folder(id: "projects", name: "Projects", role: .custom)
        for _ in 0 ..< 2 {
            let page = try await backend.messages(in: folder, pageToken: nil)
            #expect(page.headers.map(\.id) == ["m"])
        }
        #expect(await transport.metadataMessageRequestCount() == 1)
    }

    @Test("replaying a sparse cached boundary includes a newer row inserted before the offset")
    func replaySparseLabel() async throws {
        let old = Self.message(id: "old", threadID: "t", labels: ["INBOX"], internalDate: "1000")
        let new = Self.message(id: "new", threadID: "t", labels: ["INBOX"], internalDate: "2000")
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            pages: [GmailMessagePage(messages: [.init(id: new.id), .init(id: old.id)])],
            messages: [new, old]
        )
        let store = InMemoryGmailAccountStore()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        try await store.replaceSnapshot(Self.snapshot(messages: [old]))
        let folder = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        // A cache continuation avoids a simultaneous first-page background refresh.
        let first = try await backend.messages(in: folder, pageToken: "cached:0")
        let token = try #require(first.nextPageToken)
        #expect(first.headers.map(\.id) == ["old"])
        #expect(first.headers.first?.internalDate == Date(timeIntervalSince1970: 1))
        for _ in 0 ..< 2 {
            let page = try await backend.messages(in: folder, pageToken: token)
            #expect(page.headers.map(\.id) == ["new"])
            #expect(page.nextPageToken == nil)
        }
        #expect(await transport.metadataMessageRequestCount() == 1)
    }

    @Test("a slower window can replay each sparse boundary after another window exhausts the label")
    func replayMultipleSparsePages() async throws {
        let old = Self.message(id: "old", threadID: "a", labels: ["INBOX"], internalDate: "1000")
        let newer = Self.message(id: "newer", threadID: "b", labels: ["INBOX"], internalDate: "3000")
        let middle = Self.message(id: "middle", threadID: "c", labels: ["INBOX"], internalDate: "2000")
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            pages: [
                GmailMessagePage(messages: [.init(id: newer.id)], nextPageToken: "1"),
                GmailMessagePage(messages: [.init(id: middle.id), .init(id: old.id)])
            ],
            messages: [newer, middle, old]
        )
        let store = InMemoryGmailAccountStore()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        try await store.replaceSnapshot(Self.snapshot(messages: [old]))
        let folder = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let seed = try await backend.messages(in: folder, pageToken: "cached:0")
        #expect(seed.headers.map(\.id) == [old.id])
        let token = try #require(seed.nextPageToken)
        for _ in 0 ..< 2 {
            let first = try await backend.messages(in: folder, pageToken: token)
            #expect(first.headers.map(\.id) == [newer.id])
            let next = try #require(first.nextPageToken)
            let last = try await backend.messages(in: folder, pageToken: next)
            #expect(last.headers.map(\.id) == [middle.id])
            #expect(last.nextPageToken == nil)
        }
        #expect(await transport.metadataMessageRequestCount() == 2)
    }

    @Test("provider overlap is skipped across pages and only missing details are fetched")
    func cachedToRemotePagination() async throws {
        let labels = [GmailLabel(id: "INBOX", name: "Inbox", type: "system")]
        let old = Self.message(id: "old", threadID: "old", labels: ["INBOX"])
        let latest = Self.message(id: "latest", threadID: "t", labels: ["INBOX"])
        let transport = StubGmailTransport(
            labels: labels,
            pages: [
                GmailMessagePage(messages: [.init(id: latest.id)], nextPageToken: "1"),
                GmailMessagePage(messages: [.init(id: latest.id), .init(id: old.id), .init(id: old.id)])
            ],
            messages: [latest, old],
            repeatFirstPage: true
        )
        let store = InMemoryGmailAccountStore()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, lastFullSyncAt: Date()),
            labels: labels, messages: [latest]
        ))
        let folder = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let first = try await backend.messages(in: folder, pageToken: nil)
        #expect(first.headers.map(\.id) == ["latest"])
        let token = try #require(first.nextPageToken)
        let second = try await backend.messages(in: folder, pageToken: token)
        #expect(second.headers.map(\.id) == ["old"])
        #expect(second.nextPageToken == nil)
        // The previous caller could have been cancelled between the atomic
        // cache commit and the UI append. Replaying its cursor must still work.
        let repeated = try await backend.messages(in: folder, pageToken: token)
        #expect(repeated.headers.map(\.id) == ["old"])
        #expect(repeated.nextPageToken == nil)
        #expect(await transport.metadataMessageRequestCount() == 1)
        let refreshed = try await backend.messages(in: folder, pageToken: nil)
        #expect(Set(refreshed.headers.map(\.id)) == ["latest", "old"])
        #expect(refreshed.nextPageToken == nil)
    }

    @Test("folder rows fetch missing MIME data with bounded concurrency")
    func folderRowsUseConcurrentMetadata() async throws {
        let messages = (0 ..< 8).map { Self.message(id: "m\($0)", threadID: "t\($0)", labels: ["INBOX"]) }
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            pages: [GmailMessagePage(messages: messages.map { GmailMessageReference(id: $0.id) })],
            messages: messages,
            messageDelay: 20_000_000
        )
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: InMemoryGmailAccountStore())
        try await backend.connect()
        let page = try await backend.messages(in: Folder(id: "INBOX", name: "Inbox", role: .inbox), pageToken: nil)
        #expect(page.headers.map(\.id) == messages.map(\.id))
        #expect(await transport.metadataMessageRequestCount() == 8)
        #expect(await transport.fullMessageRequestCount() == 0)
        #expect(await transport.maximumConcurrentRequests() > 1)
        #expect(await transport.maximumConcurrentRequests() <= 4)
        #expect(await transport.batchCallSizes == [8])
    }

    @Test("cached folder rows remain readable when the remote listing fails")
    func cachedFolderSurvivesListingFailure() async throws {
        let transport = StubGmailTransport(labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")])
        let store = InMemoryGmailAccountStore()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress, lastFullSyncAt: Date()),
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            messages: [Self.message(id: "cached", threadID: "thread", labels: ["INBOX"])]
        ))
        await transport.failListings()
        let page = try await backend.messages(in: Folder(id: "INBOX", name: "Inbox", role: .inbox), pageToken: nil)
        #expect(page.headers.map(\.id) == ["cached"])
        #expect(page.nextPageToken != nil)
    }

    @Test("maps Workspace labels, display identity, and native capabilities")
    func mapsWorkspaceLabelsAndCapabilities() async throws {
        let transport = StubGmailTransport(
            profile: GmailProfile(
                emailAddress: "henrik@example.work",
                historyID: "history-1"
            ),
            labels: [
                GmailLabel(id: "INBOX", name: "Inbox", type: "system", messagesUnread: 3),
                GmailLabel(id: "ALL_MAIL", name: "All Mail", type: "system"),
                GmailLabel(id: "label-projects", name: "Projects", type: "user")
            ]
        )
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: InMemoryGmailAccountStore()
        )
        let mailBackend: any MailBackend = backend

        try await mailBackend.connect()
        let folders = try await mailBackend.folders()
        let inbox = try #require(folders.first { $0.id == "INBOX" })
        let allMail = try #require(folders.first { $0.id == "ALL_MAIL" })

        #expect(inbox.role == .inbox)
        #expect(inbox.unreadCount == 3)
        #expect(allMail.role == .allMail)
        #expect(mailBackend.capabilities.contains(.providerAPI))
        #expect(mailBackend.capabilities.contains(.oauthAuth))
        #expect(mailBackend.capabilities.contains(.serverSideSearch))
        #expect(mailBackend.capabilities.contains(.serverSideThreading))
        #expect(mailBackend.capabilities.contains(.labels))
        #expect(mailBackend.capabilities.contains(.historyDeltaSync))
        #expect(try await mailBackend.currentMailbox().displayName == "Henrik Workspace")
    }

    @Test("message headers carry Gmail inbox category labels")
    func headersCarryInboxCategoryLabels() async throws {
        let message = Self.message(id: "m-cat", threadID: "t-cat", labels: ["INBOX", "CATEGORY_PROMOTIONS"])
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            pages: [GmailMessagePage(messages: [GmailMessageReference(id: "m-cat", threadID: "t-cat")])],
            messages: [message]
        )
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: InMemoryGmailAccountStore())
        let mailBackend: any MailBackend = backend
        try await mailBackend.connect()
        let folder = try #require(try await mailBackend.folders().first)
        let page = try await mailBackend.messages(in: folder, pageToken: nil)
        #expect(page.headers[0].labels.contains("\\CATEGORY_PROMOTIONS"))
    }

    @Test("lists each account-wide Gmail message once and preserves thread identity")
    func listsAccountWideMessagesWithoutDuplicates() async throws {
        let message = Self.message(
            id: "message-1",
            threadID: "thread-7",
            labels: ["INBOX", "label-projects"]
        )
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            pages: [GmailMessagePage(
                messages: [
                    GmailMessageReference(id: "message-1", threadID: "thread-7"),
                    GmailMessageReference(id: "message-1", threadID: "thread-7")
                ]
            )],
            messages: [message]
        )
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: InMemoryGmailAccountStore()
        )
        let mailBackend: any MailBackend = backend
        try await mailBackend.connect()
        let folder = try #require(try await mailBackend.folders().first)

        let page = try await mailBackend.messages(in: folder, pageToken: nil)

        #expect(page.headers.count == 1)
        #expect(page.headers[0].id == "message-1")
        #expect(page.headers[0].threadID == "thread-7")
        #expect(page.headers[0].labels == ["\\Inbox", "label-projects"])
        #expect(page.nextPageToken == nil)
    }

    @Test("maps Gmail MIME parts and returns body from the store on a cache hit")
    func mapsBodyAndUsesCache() async throws {
        let message = Self.message(
            id: "message-2",
            threadID: "thread-2",
            labels: ["INBOX"],
            payload: GmailMessagePart(
                mimeType: "multipart/alternative",
                headers: [
                    GmailMessageHeader(name: "From", value: "Alice Example <alice@example.com>"),
                    GmailMessageHeader(name: "To", value: "Henrik <henrik@example.work>"),
                    GmailMessageHeader(name: "Subject", value: "Workspace update"),
                    GmailMessageHeader(name: "Date", value: "Tue, 25 Aug 2026 09:00:00 +0000"),
                    GmailMessageHeader(name: "Message-ID", value: "<message-2@example.com>")
                ],
                parts: [
                    GmailMessagePart(
                        partID: "plain",
                        mimeType: "text/plain",
                        body: GmailMessageBody(data: Self.base64URL("Hello from Gmail"))
                    ),
                    GmailMessagePart(
                        partID: "html",
                        mimeType: "text/html",
                        body: GmailMessageBody(data: Self.base64URL("<p>Hello from Gmail</p>"))
                    ),
                    GmailMessagePart(
                        partID: "attachment",
                        mimeType: "application/pdf",
                        filename: "invoice.pdf",
                        body: GmailMessageBody(size: 3)
                    )
                ]
            )
        )
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            messages: [message]
        )
        let store = InMemoryGmailAccountStore()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        let mailBackend: any MailBackend = backend
        try await mailBackend.connect()

        let first = try await mailBackend.body(for: "message-2")
        let second = try await mailBackend.body(for: "message-2")

        #expect(first.messageID == "message-2")
        #expect(first.plainText == "Hello from Gmail")
        #expect(first.html == "<p>Hello from Gmail</p>")
        #expect(first.attachments.map(\.name) == ["invoice.pdf"])
        #expect(second == first)
        #expect(await transport.fullMessageRequestCount() == 1)
    }

    @Test("upgrades a metadata-only cached message before building its body")
    func upgradesMetadataOnlyMessage() async throws {
        let fullMessage = Self.message(
            id: "message-upgrade",
            threadID: "thread-upgrade",
            labels: ["INBOX"],
            payload: GmailMessagePart(
                mimeType: "text/plain",
                body: GmailMessageBody(data: Self.base64URL("Fetched body"))
            )
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "message-upgrade", threadID: "thread-upgrade", labels: ["INBOX"])
        ]))
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            messages: [fullMessage]
        )
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        let mailBackend: any MailBackend = backend
        try await mailBackend.connect()

        let body = try await mailBackend.body(for: "message-upgrade")

        #expect(body.plainText == "Fetched body")
        #expect(await transport.fullMessageRequestCount() == 1)
        #expect(try await store.cachedBody(accountID: Self.account.id, messageID: "message-upgrade") == body)
    }

    @Test("upgrades a cached message whose payload is metadata-only headers")
    func upgradesMetadataPayloadMessage() async throws {
        // Label sync stores messages fetched with format=metadata: the payload
        // exists but carries only headers — no parts and no body data. Serving
        // it as the message body must trigger a full fetch, not return an
        // empty body without error.
        let fullMessage = Self.message(
            id: "message-metadata",
            threadID: "thread-metadata",
            labels: ["INBOX"],
            payload: GmailMessagePart(
                mimeType: "text/plain",
                body: GmailMessageBody(data: Self.base64URL("Fetched full body"))
            )
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(
                id: "message-metadata",
                threadID: "thread-metadata",
                labels: ["INBOX"],
                payload: GmailMessagePart(
                    mimeType: "multipart/alternative",
                    headers: [
                        GmailMessageHeader(name: "From", value: "Alice Example <alice@example.com>"),
                        GmailMessageHeader(name: "Subject", value: "Metadata only")
                    ]
                )
            )
        ]))
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            messages: [fullMessage]
        )
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        let mailBackend: any MailBackend = backend
        try await mailBackend.connect()

        let body = try await mailBackend.body(for: "message-metadata")

        #expect(body.plainText == "Fetched full body")
        #expect(await transport.fullMessageRequestCount() == 1)
    }

    @Test("quota-limited automatic search still returns cached mail but server-only search reports the pause")
    func searchWhileRateLimited() async throws {
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "local", threadID: "t", labels: ["INBOX"])
        ]))
        let failure = GmailAPIError.quotaExceeded(reason: .rateLimitExceeded, retryAfter: 120)
        let transport = StubGmailTransport(pageObserver: { _ in throw failure })
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        let result = try await backend.search(SearchQuery(folderID: "INBOX", execution: .cacheThenServer))
        #expect(result.map(\.id) == ["local"])
        await #expect(throws: failure) {
            _ = try await backend.search(SearchQuery(folderID: "INBOX", execution: .serverOnly))
        }
        await backend.disconnect()
    }

    @Test("Auto search previews one cache page, while offline fallback completes every cache page", arguments: [false, true])
    func autoSearchCachePreviewIsBounded(offline: Bool) async throws {
        let base = InMemoryGmailAccountStore()
        let messages = (0 ..< 250).map { Self.message(id: String(format: "m%03d", $0), threadID: "t", labels: ["INBOX"]) }
        try await base.replaceSnapshot(Self.snapshot(messages: messages))
        let store = SearchPagingGmailStore(base: base)
        let transport = StubGmailTransport(pages: [GmailMessagePage()], pageObserver: { _ in
            if offline { throw GmailAPIError.transportFailure }
        })
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        let progress = GmailSearchProgressRecorder()
        try await backend.connect()
        defer { Task { await backend.disconnect() } }
        let results = try await backend.searchWithProgress(
            SearchQuery(folderID: "INBOX", execution: .cacheThenServer),
            sourceID: nil
        ) { await progress.record($0) }
        #expect(results.count == (offline ? 250 : 0))
        // The server request races the cache read. The first published update
        // must still be a single cached page, even when the server replies first.
        let preview = try #require(await progress.updates.first)
        #expect(preview.coverage == .cached)
        #expect(preview.headers.count == 100)
        #expect(!preview.isComplete)
        let limits = await store.pageLimits
        #expect(limits.count == (offline ? 5 : 1))
        #expect(limits.allSatisfy { $0 == 100 })
        #expect(await progress.updates.last?.coverage == (offline ? .cached : .server))
        #expect(await progress.updates.last?.isComplete == true)
    }

    @Test("later-page authentication and retry errors keep their recovery type", arguments: [false, true])
    func searchPreservesProviderRecoveryErrors(authentication: Bool) async throws {
        let transport = StubGmailTransport(pages: [GmailMessagePage(nextPageToken: "1")], pageObserver: { token in
            if token != nil {
                if authentication { throw GmailAPIError.reauthenticationRequired }
                throw GmailAPIError.retryable(statusCode: 503, retryAfter: 30)
            }
        })
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: InMemoryGmailAccountStore())
        try await backend.connect()
        defer { Task { await backend.disconnect() } }
        do {
            _ = try await backend.search(SearchQuery(text: "invoice", execution: .serverOnly))
            Issue.record("Expected typed provider error")
        } catch {
            if authentication {
                guard case MailBackendError.authenticationRequired = error
                else { Issue.record("Lost reauthentication error"); return }
            } else {
                #expect(error as? GmailAPIError == .retryable(statusCode: 503, retryAfter: 30))
            }
        }
    }

    @Test("a retired search cannot publish or store a late message in a replacement account")
    func retiredSearchRejectsLateFetch() async throws {
        let gate = GmailSearchFetchGate()
        let message = Self.message(id: "old", threadID: "t", labels: ["INBOX"])
        let transport = StubGmailTransport(
            pages: [GmailMessagePage(messages: [.init(id: "old")])],
            messages: [message],
            messageObserver: { _ in await gate.pause() }
        )
        let store = InMemoryGmailAccountStore()
        let progress = GmailSearchProgressRecorder()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        let request = Task {
            try await backend
                .searchWithProgress(SearchQuery(folderID: "INBOX", execution: .serverOnly), sourceID: nil) {
                    await progress.record($0)
                }
        }
        await gate.waitForStart()
        await backend.disconnect()
        try await store.replaceSnapshot(Self.snapshot(messages: [Self.message(
            id: "replacement",
            threadID: "new",
            labels: ["INBOX"]
        )]))
        await gate.release()
        await #expect(throws: MailBackendError.self) { _ = try await request.value }
        #expect(await progress.updates.isEmpty)
        #expect(try await store.messages(accountID: Self.account.id).map(\.id) == ["replacement"])
    }

    @Test("later page failure preserves partial progress without cached or server completion")
    func latePageFailureDoesNotComplete() async throws {
        let message = Self.message(id: "first", threadID: "t", labels: ["INBOX"])
        let transport = StubGmailTransport(
            pages: [GmailMessagePage(messages: [.init(id: "first")], nextPageToken: "1")],
            messages: [message],
            pageObserver: { token in
                if token != nil { throw URLError(.notConnectedToInternet) }
            }
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [Self.message(id: "cached", threadID: "c", labels: ["INBOX"])]))
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        let progress = GmailSearchProgressRecorder()
        try await backend.connect()
        defer { Task { await backend.disconnect() } }
        await #expect(throws: URLError.self) {
            _ = try await backend
                .searchWithProgress(SearchQuery(folderID: "INBOX", execution: .cacheThenServer), sourceID: nil) {
                    await progress.record($0)
                }
        }
        let updates = await progress.updates
        #expect(updates.first?.coverage == .cached)
        #expect(updates.last?.headers.first?.id == "first")
        #expect(!updates.contains { $0.isComplete })
    }

    @Test("custom label searches use stable IDs and preserve negative predicates")
    func searchUsesStableLabelAndNegativePredicates() async throws {
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "projects", name: "Team \"Plans\"", type: "user")],
            pages: [GmailMessagePage()]
        )
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: InMemoryGmailAccountStore())
        try await backend.connect()
        defer { Task { await backend.disconnect() } }
        _ = try await backend.search(SearchQuery(
            folderID: "projects",
            hasAttachments: false,
            isUnread: false,
            isFlagged: false,
            execution: .serverOnly
        ))
        #expect(await transport.requestedLabelID == "projects")
        #expect(await transport.lastQuery() == "-has:attachment is:read -is:starred")
    }

    @Test("All Mail consistently excludes Spam and Trash online and offline")
    func allMailScopeIsConsistent() async throws {
        let messages = [Self.message(id: "kept", threadID: "t", labels: ["INBOX"]),
                        Self.message(id: "spam", threadID: "s", labels: ["SPAM"]),
                        Self.message(id: "trash", threadID: "r", labels: ["TRASH"])]
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: messages))
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "ALL_MAIL", name: "All Mail", type: "system")],
            pages: [GmailMessagePage(messages: [.init(id: "kept")])]
        )
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        let local = try await backend.search(SearchQuery(folderID: "ALL_MAIL", execution: .cacheOnly))
        #expect(local.map(\.id) == ["kept"])
        let allFolders = try await backend.search(SearchQuery(execution: .cacheOnly))
        #expect(allFolders.map(\.id) == ["kept"])
        let explicit = try await backend.search(SearchQuery(folderID: "TRASH", execution: .cacheOnly))
        #expect(explicit.map(\.id) == ["trash"])
        try await backend.connect()
        defer { Task { await backend.disconnect() } }
        let online = try await backend.search(SearchQuery(folderID: "ALL_MAIL", execution: .serverOnly))
        #expect(online.map(\.id) == ["kept"])
        #expect(online.first?.folderID == "ALL_MAIL")
        #expect(await transport.lastQuery() == "-in:spam -in:trash")
        #expect(await transport.lastIncludeSpamTrash() == false)
    }

    @Test("Gmail progress arrives before later pages and cancellation stops paging", arguments: [false, true])
    func progressiveSearchCanCancel(cancel: Bool) async throws {
        let progress = GmailSearchProgressRecorder()
        let first = Self.message(id: "first", threadID: "t1", labels: ["INBOX"])
        let last = Self.message(id: "last", threadID: "t2", labels: ["INBOX"])
        let transport = StubGmailTransport(pages: [
            GmailMessagePage(messages: [.init(id: first.id)], nextPageToken: "1"),
            GmailMessagePage(messages: [], nextPageToken: "2"),
            GmailMessagePage(messages: [.init(id: last.id)])
        ], messages: [first, last], pageObserver: { token in
            if token != nil { #expect(await progress.updates.first?.headers.first?.id == "first") }
        })
        let store = InMemoryGmailAccountStore()
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
        try await backend.connect()
        defer { Task { await backend.disconnect() } }
        let service = try #require(backend.extensionService(ProgressiveMailSearching.self))
        let task = Task {
            try await service.searchWithProgress(
                SearchQuery(folderID: "INBOX", execution: .serverOnly),
                sourceID: MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
            ) {
                await progress.record($0)
                if cancel { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        if cancel {
            await #expect(throws: CancellationError.self) { _ = try await task.value }
            #expect(await transport.requestedTokens == [nil])
            #expect(await progress.updates.count == 1)
        } else {
            let result = try await task.value
            #expect(result.map(\.id) == ["first", "last"])
            #expect(await progress.updates.last?.isComplete == true)
            #expect(await progress.updates.last?.coverage == .server)
            #expect(await transport.requestedTokens == [nil, "1", "2"])
        }
        let limits = await transport.requestedLimits
        #expect(limits.allSatisfy { $0 == 50 })
        #expect(try await store.messages(accountID: Self.account.id).isEmpty)
        #expect(await transport.attachmentRequestCount() == 0)
    }

    @Test("Gmail cursor cycles fail instead of claiming complete search")
    func searchCursorCycleFails() async throws {
        let transport = StubGmailTransport(pages: [GmailMessagePage(nextPageToken: "1"), GmailMessagePage(nextPageToken: "1")])
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: InMemoryGmailAccountStore())
        try await backend.connect()
        defer { Task { await backend.disconnect() } }
        await #expect(throws: MailBackendError.self) { _ = try await backend.search(SearchQuery(
            text: "invoice",
            execution: .serverOnly
        )) }
        #expect(await transport.requestedTokens == [nil, "1"])
    }

    @Test("search message fetching is concurrent but bounded")
    func searchFetchConcurrencyIsBounded() async throws {
        let messages = (0 ..< 12).map { Self.message(id: "m\($0)", threadID: "t", labels: ["INBOX"]) }
        let transport = StubGmailTransport(
            pages: [GmailMessagePage(messages: messages.map { .init(id: $0.id) })],
            messages: messages,
            messageDelay: 10_000_000
        )
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: InMemoryGmailAccountStore())
        try await backend.connect()
        defer { Task { await backend.disconnect() } }
        #expect(try await backend.search(SearchQuery(folderID: "INBOX", execution: .serverOnly)).count == 12)
        let maximum = await transport.maximumConcurrentRequests()
        #expect(maximum > 1)
        #expect(maximum <= 4)
    }

    @Test("page-1 progressive search streams the lead viewport batch before hydrating remaining hits")
    func progressiveSearchStreamsLeadViewportBatchFirst() async throws {
        let messages = (0 ..< 24).map { Self.message(id: "m\($0)", threadID: "t\($0)", labels: ["INBOX"]) }
        let transport = StubGmailTransport(
            pages: [GmailMessagePage(messages: messages.map { .init(id: $0.id) })],
            messages: messages
        )
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: InMemoryGmailAccountStore())
        try await backend.connect()
        defer { Task { await backend.disconnect() } }
        let service = try #require(backend.extensionService(ProgressiveMailSearching.self))
        let progress = GmailSearchProgressRecorder()
        let result = try await service.searchWithProgress(
            SearchQuery(folderID: "INBOX", execution: .serverOnly),
            sourceID: MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        ) { update in
            await progress.record(update)
        }
        #expect(result.count == 24)
        let serverBatches = await progress.updates.filter { $0.coverage == .server && !$0.headers.isEmpty }
        #expect(serverBatches.count == 2)
        #expect(serverBatches[0].headers.count == 16)
        #expect(serverBatches[1].headers.count == 8)
    }

    @Test("cached search works disconnected and respects secondary label membership")
    func cachedSearchUsesMembershipOffline() async throws {
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [Self.message(
            id: "both",
            threadID: "t",
            labels: ["INBOX", "projects"]
        )]))
        let backend = GmailAPIBackend(account: Self.account, transport: StubGmailTransport(), store: store)
        let results = try await backend.search(SearchQuery(folderID: "projects", execution: .cacheOnly))
        #expect(results.map(\.id) == ["both"])
        #expect(results.first?.folderID == "projects")
    }

    @Test("cachedFolders works disconnected with canonical Trash/Spam roles and fails closed when cache is empty")
    func cachedFoldersWorksDisconnectedAndFailsClosedWhenEmpty() async throws {
        // 1. Disconnected with cached labels -> succeeds without calling folders(), includes TRASH & SPAM roles.
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [Self.message(
            id: "m-inbox",
            threadID: "t1",
            labels: ["INBOX"]
        )]))
        let disconnectedWithCache = GmailAPIBackend(
            account: Self.account,
            transport: StubGmailTransport(),
            store: store
        )
        await #expect(throws: MailBackendError.self) {
            _ = try await disconnectedWithCache.folders()
        }
        let cached = try await disconnectedWithCache.cachedFolders()
        #expect(cached.contains(where: { $0.id == "INBOX" && $0.role == .inbox }))
        #expect(cached.contains(where: { $0.role == .trash }))
        #expect(cached.contains(where: { $0.role == .spam }))

        let sourceID = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        let scopedCached = try await disconnectedWithCache.cachedFolders(in: sourceID)
        #expect(scopedCached.contains(where: { $0.id == "INBOX" }))

        // 2. Disconnected with empty/unsynced store -> throws MailBackendError.notConnected (fail closed).
        let emptyStore = InMemoryGmailAccountStore()
        let disconnectedEmpty = GmailAPIBackend(
            account: Self.account,
            transport: StubGmailTransport(),
            store: emptyStore
        )
        await #expect(throws: MailBackendError.self) {
            _ = try await disconnectedEmpty.cachedFolders()
        }
    }

    @Test("Gmail search returns a match beyond the former five-thousand cap")
    func searchBeyondFormerCap() async throws {
        let messages = (0 ..< 5001).map { Self.message(id: "m\($0)", threadID: "t\($0)", labels: ["INBOX"]) }
        var pages: [GmailMessagePage] = []
        for start in stride(from: 0, to: messages.count, by: 50) {
            let end = min(start + 50, messages.count)
            let references: [GmailMessageReference] = messages[start ..< end].map { GmailMessageReference(id: $0.id) }
            let nextToken: String? = end < messages.count ? String(start / 50 + 1) : nil
            pages.append(GmailMessagePage(messages: references, nextPageToken: nextToken))
        }
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: messages))
        let backend = GmailAPIBackend(account: Self.account, transport: StubGmailTransport(pages: pages), store: store)
        try await backend.connect()
        defer { Task { await backend.disconnect() } }
        let results = try await backend.search(SearchQuery(folderID: "INBOX", execution: .serverOnly))
        #expect(results.count == 5001)
        #expect(results.last?.id == "m5000")
    }

    @Test("uses Gmail q syntax for server search and deduplicates results")
    func searchesWithGmailQuery() async throws {
        let message = Self.message(id: "message-3", threadID: "thread-3", labels: ["INBOX"])
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            pages: [GmailMessagePage(messages: [GmailMessageReference(id: "message-3")])],
            messages: [message]
        )
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: InMemoryGmailAccountStore()
        )
        let mailBackend: any MailBackend = backend
        try await mailBackend.connect()

        let results = try await mailBackend.search(SearchQuery(
            text: "status:open",
            from: "alice@example.com",
            hasAttachments: true,
            isUnread: true
        ))

        #expect(results.map(\.id) == ["message-3"])
        #expect(await transport.lastQuery() == "status:open from:alice@example.com has:attachment is:unread")
    }

    @Test("quotes multiword sender names in Gmail server search queries")
    func searchesQuotesMultiwordSenderNames() async throws {
        let message = Self.message(id: "message-4", threadID: "thread-4", labels: ["INBOX"])
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            pages: [GmailMessagePage(messages: [GmailMessageReference(id: "message-4")])],
            messages: [message]
        )
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: InMemoryGmailAccountStore()
        )
        let mailBackend: any MailBackend = backend
        try await mailBackend.connect()

        _ = try await mailBackend.search(SearchQuery(
            text: "invoice",
            from: "Maya Patel"
        ))

        #expect(await transport.lastQuery() == #"invoice from:"Maya Patel""#)
    }

    @Test("paginates server search and scopes native folders")
    func paginatesAndScopesSearch() async throws {
        let first = Self.message(id: "message-page-1", threadID: "thread-1", labels: ["INBOX"])
        let second = Self.message(id: "message-page-2", threadID: "thread-2", labels: ["INBOX"])
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            pages: [
                GmailMessagePage(messages: [.init(id: first.id)], nextPageToken: "1"),
                GmailMessagePage(messages: [.init(id: second.id)])
            ],
            messages: [first, second]
        )
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: InMemoryGmailAccountStore())
        let mailBackend: any MailBackend = backend
        try await mailBackend.connect()

        let results = try await mailBackend.search(SearchQuery(folderID: "INBOX"))

        #expect(results.map(\.id) == [first.id, second.id])
        #expect(await transport.lastQuery() == "in:inbox")
        #expect(await transport.lastIncludeSpamTrash() == false)
        // Server search fetches lightweight metadata headers rather than full MIME payloads.
        #expect(await transport.fullMessageRequestCount() == 0)
        #expect(await transport.metadataMessageRequestCount() == 2)
    }

    @Test("cached search prefers INBOX over IMPORTANT state label for folder provenance")
    func cachedSearchPrefersInboxOverImportantLabel() async throws {
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress),
            labels: [
                GmailLabel(id: "IMPORTANT", name: "Important", type: "system"),
                GmailLabel(id: "INBOX", name: "Inbox", type: "system"),
                GmailLabel(id: "UNREAD", name: "Unread", type: "system")
            ],
            messages: [
                Self.message(
                    id: "msg-important-inbox",
                    threadID: "t-1",
                    labels: ["IMPORTANT", "INBOX", "UNREAD"],
                    payload: GmailMessagePart(headers: [
                        GmailMessageHeader(name: "From", value: "Alice <alice@example.com>")
                    ])
                )
            ]
        ))
        let backend = GmailAPIBackend(account: Self.account, transport: StubGmailTransport(), store: store)
        let results = try await backend.search(SearchQuery(from: "alice@example.com", execution: .cacheOnly))
        #expect(results.map(\.id) == ["msg-important-inbox"])
        #expect(results.first?.folderID == "INBOX")
    }

    @Test("cached sender search preserves substring matching across emails and display names")
    func cachedSenderSearchPreservesSubstringMatching() async throws {
        let store = InMemoryGmailAccountStore()
        var messages: [GmailMessage] = [
            Self.message(
                id: "msg-exact",
                threadID: "t-exact",
                labels: ["INBOX"],
                payload: GmailMessagePart(headers: [
                    GmailMessageHeader(name: "From", value: "Ann <ann@example.com>")
                ])
            ),
            Self.message(
                id: "msg-substring-email",
                threadID: "t-sub",
                labels: ["INBOX"],
                payload: GmailMessagePart(headers: [
                    GmailMessageHeader(name: "From", value: "Joann <joann@example.com>")
                ])
            ),
            Self.message(
                id: "msg-substring-name",
                threadID: "t-name",
                labels: ["INBOX"],
                payload: GmailMessagePart(headers: [
                    GmailMessageHeader(name: "From", value: "ann@example.com via Support <noreply@help.test>")
                ])
            )
        ]
        for idx in 0 ..< 260 {
            messages.append(Self.message(
                id: "msg-filler-\(idx)",
                threadID: "t-filler-\(idx)",
                labels: ["INBOX"],
                payload: GmailMessagePart(headers: [
                    GmailMessageHeader(name: "From", value: "Other \(idx) <other\(idx)@example.org>")
                ])
            ))
        }
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.account.id,
            state: GmailAccountState(accountID: Self.account.id, emailAddress: Self.account.emailAddress),
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            messages: messages
        ))
        let backend = GmailAPIBackend(account: Self.account, transport: StubGmailTransport(), store: store)
        let results = try await backend.search(SearchQuery(from: "ann@example.com", execution: .cacheOnly))
        #expect(Set(results.map(\.id)) == Set(["msg-exact", "msg-substring-email", "msg-substring-name"]))
    }

    @Test("preserves inline attachment bytes without provider attachment ID when readCache strips body data")
    func preservesInlineAttachmentBytesWithoutProviderAttachmentID() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-inline-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sqliteStore = try SQLiteGmailAccountStore(databaseURL: directory.appendingPathComponent("mail.sqlite"))
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
        let encodedPNG = pngBytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let encodedHTML = Data("<p><img src=\"cid:logo@brev\"></p>".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        let fullMessage = Self.message(
            id: "msg-inline-only",
            threadID: "t-inline",
            labels: ["INBOX"],
            payload: GmailMessagePart(
                mimeType: "multipart/related",
                headers: [
                    GmailMessageHeader(name: "From", value: "Sender <sender@example.com>"),
                    GmailMessageHeader(name: "Subject", value: "Inline logo")
                ],
                parts: [
                    GmailMessagePart(
                        partID: "0",
                        mimeType: "text/html",
                        body: GmailMessageBody(size: encodedHTML.count, data: encodedHTML)
                    ),
                    GmailMessagePart(
                        partID: "1",
                        mimeType: "image/png",
                        headers: [GmailMessageHeader(name: "Content-ID", value: "<logo@brev>")],
                        body: GmailMessageBody(size: pngBytes.count, data: encodedPNG)
                    )
                ]
            )
        )
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            messages: [fullMessage]
        )
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: sqliteStore
        )
        try await backend.connect()

        let body = try await backend.body(for: fullMessage.id)
        let attachment = try #require(body.attachments.first)
        let downloaded = try await backend.downloadAttachment(attachment)
        #expect(downloaded == pngBytes)
        #expect(await transport.attachmentRequestCount() == 0)

        // Text/HTML payload is stripped in `gmail_messages` while inline-only attachment bytes remain recoverable.
        let storedMessage = try #require(try await sqliteStore.message(accountID: Self.account.id, messageID: fullMessage.id))
        #expect(storedMessage.payload?.parts.first?.body?.data == nil)
        #expect(storedMessage.payload?.parts.last?.body?.data == encodedPNG)
    }

    @Test("retention evicts Gmail body, raw, and attachment caches by age and pins")
    func retentionEvictsCachedContent() async throws {
        let old = Self.message(
            id: "old",
            threadID: "old-thread",
            labels: ["INBOX", "STARRED"],
            payload: GmailMessagePart(mimeType: "text/plain"),
            internalDate: "0"
        )
        let recent = Self.message(
            id: "recent",
            threadID: "recent-thread",
            labels: ["INBOX"],
            payload: GmailMessagePart(mimeType: "text/plain"),
            internalDate: "4102444800000"
        )
        let starred = Self.message(id: "star", threadID: "star-thread", labels: ["STARRED"],
                                   payload: GmailMessagePart(mimeType: "text/plain"), internalDate: "4102444800000")
        let store = CountingAcceleratedGmailStore(base: InMemoryGmailAccountStore())
        try await store.replaceSnapshot(Self.snapshot(messages: [old, recent, starred]))
        try await store.storeBody(MessageBody(messageID: old.id, plainText: "old"), accountID: Self.account.id)
        try await store.storeBody(MessageBody(messageID: recent.id, plainText: "recent"), accountID: Self.account.id)
        try await store.storeBody(MessageBody(messageID: starred.id, plainText: "star"), accountID: Self.account.id)
        try await store.storeRawSource("old", accountID: Self.account.id, messageID: old.id)
        try await store.storeAttachment(Data("old".utf8), accountID: Self.account.id, attachmentID: "gmail-attachment:old:part")
        let backend = GmailAPIBackend(account: Self.account, transport: StubGmailTransport(), store: store)

        try await backend.applyRetention(
            policies: [
                "INBOX": FolderBodyRetention(days: 7, keepsBodies: true),
                "STARRED": FolderBodyRetention(days: nil, keepsBodies: false)
            ],
            sourceID: MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id), keepingMessageIDs: [old.id]
        )
        #expect(try await store.cachedBody(accountID: Self.account.id, messageID: old.id) != nil)

        #expect(await store.accountScanCount == 1)
        #expect(try await store.cachedBody(accountID: Self.account.id, messageID: starred.id) == nil)
        #expect(try await store.cachedBody(accountID: Self.account.id, messageID: recent.id) != nil)

        await backend.applyRetention(folderID: "INBOX", retentionDays: nil, keepsBodies: false, keepingMessageIDs: [])
        #expect(try await store.cachedBody(accountID: Self.account.id, messageID: old.id) == nil)
        #expect(try await store.cachedBody(accountID: Self.account.id, messageID: recent.id) == nil)
        #expect(try await store.cachedRawSource(accountID: Self.account.id, messageID: old.id) == nil)
        #expect(try await store.cachedAttachment(accountID: Self.account.id, attachmentID: "gmail-attachment:old:part") == nil)
        for id in [old.id, recent.id] {
            let stored = try await store.message(accountID: Self.account.id, messageID: id)
            #expect(stored?.payload?.body == nil)
            #expect(stored?.payload?.parts.isEmpty == true)
        }
    }

    @Test("messages keep their sender and subject when retention removes their content")
    func retentionKeepsSenderAndSubject() async throws {
        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        let old = Self.message(
            id: "old", threadID: "thread", labels: ["INBOX"],
            payload: GmailMessagePart(
                mimeType: "multipart/mixed",
                headers: [
                    GmailMessageHeader(name: "FROM", value: "Maya <maya@example.org>"),
                    GmailMessageHeader(name: "Subject", value: "Cabin weekend"),
                    GmailMessageHeader(name: "X-Private-Trace", value: "trace")
                ],
                parts: [GmailMessagePart(
                    partID: "0", mimeType: "text/plain", body: GmailMessageBody(data: Self.base64URL("Hello"))
                )]
            ),
            internalDate: "0"
        )
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [old]))
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")], messages: [old]
        )
        let backend = GmailAPIBackend(account: Self.account, transport: transport, store: store)

        try await backend.applyRetention(
            policies: ["INBOX": FolderBodyRetention(days: 90, keepsBodies: true)],
            sourceID: source, keepingMessageIDs: []
        )

        let stored = try #require(try await store.message(accountID: Self.account.id, messageID: old.id)?.payload)
        #expect(stored.parts.isEmpty)
        #expect(stored.headers.map(\.name) == ["FROM", "Subject"])
        let anchor = ConversationMember(
            sourceID: source,
            header: MessageHeader(
                id: "newest", threadID: "thread", folderID: "INBOX",
                from: Correspondent(email: "sender@example.org"), subject: "Re: Cabin weekend", snippet: "", date: Date()
            ),
            folderGeneration: 1
        )
        let provider = try #require(backend.extensionService(CachedConversationProviding.self))
        let member = try #require(try await provider.cachedConversation(around: anchor, includeSpamAndTrash: false)
            .members.first { $0.header.id == old.id })
        #expect(member.header.from.email == "maya@example.org")
        #expect(member.header.subject == "Cabin weekend")
    }

    @Test("uses raw-source and attachment caches before transport fetches")
    func cachesRawSourceAndAttachmentBytes() async throws {
        let message = Self.message(
            id: "message-raw",
            threadID: "thread-raw",
            labels: ["INBOX"],
            payload: GmailMessagePart(
                partID: "attachment",
                mimeType: "application/pdf",
                filename: "report.pdf",
                body: GmailMessageBody(size: 2)
            ),
            raw: Self.base64URL("Subject: Raw\r\n\r\nHello")
        )
        let transport = StubGmailTransport(
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            messages: [message]
        )
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: transport,
            store: InMemoryGmailAccountStore()
        )
        let mailBackend: any MailBackend = backend
        try await mailBackend.connect()
        let attachment = Attachment(
            id: "gmail-attachment:message-raw:attachment",
            name: "report.pdf",
            mimeType: "application/pdf",
            sizeBytes: 2,
            resource: "message-raw|attachment"
        )

        #expect(try await mailBackend.rawSource(for: "message-raw") == "Subject: Raw\r\n\r\nHello")
        #expect(try await mailBackend.rawSource(for: "message-raw") == "Subject: Raw\r\n\r\nHello")
        #expect(try await mailBackend.downloadAttachment(attachment) == Data("Hi".utf8))
        #expect(try await mailBackend.downloadAttachment(attachment) == Data("Hi".utf8))
        #expect(await transport.rawMessageRequestCount() == 1)
        #expect(await transport.attachmentRequestCount() == 1)
    }

    @Test("Gmail original MIME bytes survive restart and are available offline")
    func originalMIMEBytesSurviveRestart() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-raw-mime-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let raw = Data("Content-Type: text/plain; charset=iso-8859-1\r\n\r\n".utf8) + Data([0xE5, 0xF8, 0xE6])
        let encoded = raw.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let message = GmailMessage(id: "raw-eight-bit", threadID: "thread", labelIDs: ["INBOX"], raw: encoded)
        let transport = StubGmailTransport(messages: [message])
        let source = MailSourceID(accountID: Self.account.id, mailboxID: Self.account.id)
        do {
            let store = try SQLiteGmailAccountStore(databaseURL: url)
            try await store.replaceSnapshot(Self.snapshot(messages: [message]))
            try await store.storeRawSource("Legacy decoded text", accountID: Self.account.id, messageID: message.id)
            let backend: any MailBackend = GmailAPIBackend(account: Self.account, transport: transport, store: store)
            try await backend.connect()
            #expect(try await backend.rawMessageData(for: message.id, sourceID: source) == raw)
            await backend.disconnect()
        }
        let reopened = try SQLiteGmailAccountStore(databaseURL: url)
        let offline: any MailBackend = GmailAPIBackend(account: Self.account, transport: transport, store: reopened)
        #expect(offline.extendedCapabilities.contains(.rawMessageBytes))
        #expect(try await offline.rawSource(for: message.id, sourceID: source).hasSuffix("åøæ"))
        #expect(try await offline.rawMessageData(for: message.id, sourceID: source) == raw)
        #expect(await transport.rawMessageRequestCount() == 1)
        await #expect(throws: MailBackendError.self) {
            _ = try await offline.rawMessageData(for: message.id, sourceID: MailSourceID(accountID: "other", mailboxID: "other"))
        }
    }

    @Test("read-only slice rejects mutations through the public backend contract")
    func rejectsMutations() async throws {
        let backend = GmailAPIBackend(
            account: Self.account,
            transport: StubGmailTransport(),
            store: InMemoryGmailAccountStore()
        )
        let mailBackend: any MailBackend = backend

        do {
            try await mailBackend.setRead(true, for: ["message-1"])
            Issue.record("Expected setRead to be unsupported")
        } catch let error as MailBackendError {
            guard case .notSupported = error else { Issue.record("Unexpected backend error"); return }
        }
    }

    private static let account = BrevAccount(
        id: "gmail-api:google-subject-1",
        displayName: "Henrik Workspace",
        emailAddress: "henrik@example.work",
        backendIdentifier: "gmail-api",
        backendDisplayName: "Gmail"
    )

    private static func snapshot(messages: [GmailMessage]) -> GmailAccountSnapshot {
        GmailAccountSnapshot(
            accountID: account.id,
            state: GmailAccountState(accountID: account.id, emailAddress: account.emailAddress, historyID: "1"),
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            messages: messages
        )
    }

    private static func message(
        id: String,
        threadID: String,
        labels: [String],
        payload: GmailMessagePart? = nil,
        raw: String? = nil,
        internalDate: String = "1787648400000",
        snippet: String? = nil
    ) -> GmailMessage {
        GmailMessage(
            id: id,
            threadID: threadID,
            labelIDs: labels,
            snippet: snippet ?? "Snippet for \(id)",
            internalDate: internalDate,
            payload: payload,
            raw: raw
        )
    }

    private static func base64URL(_ value: String) -> String {
        base64URL(Data(value.utf8))
    }

    private static func base64URL(_ data: Data) -> String {
        data
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }
}

private actor StubGmailRelatedConsent: RelatedConversationConsenting {
    private var consented: Bool

    init(consented: Bool) {
        self.consented = consented
    }

    func setConsented(_ value: Bool) {
        consented = value
    }

    func isRelatedConversationConsented(accountID: BrevAccount.ID) async -> Bool {
        consented
    }
}

private actor GmailConversationCoverageCollector {
    private(set) var values: [ConversationCoverage] = []

    func append(_ coverage: ConversationCoverage) {
        values.append(coverage)
    }
}

private actor StubGmailTransport: GmailAPITransporting {
    private let profileValue: GmailProfile
    private let labelsValue: [GmailLabel]
    private let pages: [GmailMessagePage]
    private let messages: [String: GmailMessage]
    private var listingFailure = false
    private(set) var networkCalls = 0
    private let messageDelay: UInt64
    private let messageObserver: (@Sendable (String) async -> Void)?
    private let pageObserver: (@Sendable (String?) async throws -> Void)?
    private(set) var requestedTokens: [String?] = []
    private(set) var requestedLimits: [Int] = []
    private var concurrentRequests = 0
    private var maximumRequests = 0
    func failListings() { listingFailure = true }
    func maximumConcurrentRequests() -> Int { maximumRequests }
    private let repeatFirstPage: Bool
    private var nextPageIndex = 0
    private var query: String?
    private(set) var requestedLabelID: String?
    private var fullRequests = 0
    private var metadataRequests = 0
    private var rawRequests = 0
    private var attachmentRequests = 0
    private var includeSpamTrash = false

    init(
        profile: GmailProfile = GmailProfile(emailAddress: "henrik@example.work", historyID: "history-1"),
        labels: [GmailLabel] = [],
        pages: [GmailMessagePage] = [],
        messages: [GmailMessage] = [],
        repeatFirstPage: Bool = false,
        messageDelay: UInt64 = 0,
        pageObserver: (@Sendable (String?) async throws -> Void)? = nil,
        messageObserver: (@Sendable (String) async -> Void)? = nil
    ) {
        self.repeatFirstPage = repeatFirstPage
        self.messageDelay = messageDelay
        self.pageObserver = pageObserver
        self.messageObserver = messageObserver
        profileValue = profile
        labelsValue = labels
        self.pages = pages
        self.messages = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
    }

    func profile() async throws -> GmailProfile { networkCalls += 1; return profileValue }
    func listLabels() async throws -> [GmailLabel] { networkCalls += 1; return labelsValue }

    func listMessages(
        labelID: String?,
        query: String?,
        pageToken: String?,
        maxResults: Int
    ) async throws -> GmailMessagePage {
        networkCalls += 1
        requestedTokens.append(pageToken)
        requestedLimits.append(maxResults)
        try await pageObserver?(pageToken)
        if listingFailure { throw URLError(.notConnectedToInternet) }
        self.query = query
        requestedLabelID = labelID
        includeSpamTrash = false
        if let pageToken, let index = Int(pageToken) {
            return pages.indices.contains(index) ? pages[index] : GmailMessagePage()
        }
        defer { if !repeatFirstPage { nextPageIndex += 1 } }
        return pages.indices.contains(nextPageIndex) ? pages[nextPageIndex] : GmailMessagePage()
    }

    func listMessages(
        labelID: String?,
        query: String?,
        pageToken: String?,
        maxResults: Int,
        includeSpamTrash: Bool
    ) async throws -> GmailMessagePage {
        self.includeSpamTrash = includeSpamTrash
        return try await listMessages(labelID: labelID, query: query, pageToken: pageToken, maxResults: maxResults)
    }

    private(set) var batchCallSizes: [Int] = []

    func getMessages(
        messageIDs: [String],
        format: GmailMessageFormat,
        metadataHeaders: [String],
        maxConcurrentRequests: Int
    ) async throws -> [String: Result<GmailMessage, GmailAPIError>] {
        batchCallSizes.append(messageIDs.count)
        return try await gmailFetchIndividually(ids: messageIDs, maxConcurrent: maxConcurrentRequests) { id in
            try await self.getMessage(messageID: id, format: format)
        }
    }

    func getMessage(messageID: String, format: GmailMessageFormat) async throws -> GmailMessage {
        networkCalls += 1
        concurrentRequests += 1
        maximumRequests = max(maximumRequests, concurrentRequests)
        defer { concurrentRequests -= 1 }
        await messageObserver?(messageID)
        if messageDelay > 0 { try await Task.sleep(nanoseconds: messageDelay) }
        if format == .full { fullRequests += 1 }
        if format == .metadata { metadataRequests += 1 }
        if format == .raw { rawRequests += 1 }
        guard let message = messages[messageID] else { throw GmailAPIError.httpFailure(statusCode: 404) }
        return message
    }

    func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment {
        networkCalls += 1
        attachmentRequests += 1
        return GmailAttachment(id: attachmentID, messageID: messageID, data: "SGk=")
    }

    private var threadResult: GmailThread?
    private var threadFailure: Error?
    private(set) var threadRequests: [(threadID: String, metadataHeaders: [String])] = []

    func setThreadResult(_ thread: GmailThread?) {
        threadResult = thread
    }

    func setThreadFailure(_ error: Error?) {
        threadFailure = error
    }

    func getThread(threadID: String, metadataHeaders: [String]) async throws -> GmailThread {
        networkCalls += 1
        threadRequests.append((threadID: threadID, metadataHeaders: metadataHeaders))
        if let threadFailure { throw threadFailure }
        guard let threadResult else { throw GmailAPIError.httpFailure(statusCode: 404) }
        return threadResult
    }

    func lastQuery() -> String? { query }
    func lastIncludeSpamTrash() -> Bool { includeSpamTrash }
    func fullMessageRequestCount() -> Int { fullRequests }
    func metadataMessageRequestCount() -> Int { metadataRequests }
    func rawMessageRequestCount() -> Int { rawRequests }
    func attachmentRequestCount() -> Int { attachmentRequests }
}

private actor GmailSearchProgressRecorder {
    var updates: [MailSearchUpdate] = []
    func record(_ update: MailSearchUpdate) { updates.append(update) }
}

private actor GmailSearchFetchGate {
    private var started = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    func pause() async {
        started = true
        startWaiter?.resume(); startWaiter = nil
        await withCheckedContinuation { releaseWaiter = $0 }
    }

    func waitForStart() async {
        guard !started else { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func release() { releaseWaiter?.resume(); releaseWaiter = nil }
}

private actor SearchPagingGmailStore: GmailAccountStore {
    let base: any GmailAccountStore
    private(set) var pageLimits: [Int] = []
    init(base: any GmailAccountStore) { self.base = base }
    func removeAccount(accountID: String) async throws { try await base.removeAccount(accountID: accountID) }
    func accountState(accountID: String) async throws -> GmailAccountState? { try await base.accountState(accountID: accountID) }
    func replaceSnapshot(_ snapshot: GmailAccountSnapshot) async throws { try await base.replaceSnapshot(snapshot) }
    func apply(_ delta: GmailStoreDelta) async throws { try await base.apply(delta) }
    func messages(accountID: String) async throws -> [GmailMessage] {
        Issue.record("Search must not materialize the entire account cache")
        throw GmailAccountStoreError.databaseFailure
    }

    func cachedSearchPage(accountID: String, afterMessageID: String?, limit: Int) async throws -> [GmailMessage] {
        pageLimits.append(limit)
        return try await base.cachedSearchPage(accountID: accountID, afterMessageID: afterMessageID, limit: limit)
    }

    func message(accountID: String, messageID: String) async throws -> GmailMessage? { try await base.message(
        accountID: accountID,
        messageID: messageID
    ) }
    func labels(accountID: String) async throws -> [GmailLabel] { try await base.labels(accountID: accountID) }
    func messageLabelIDs(accountID: String, messageID: String) async throws -> [String] { try await base.messageLabelIDs(
        accountID: accountID,
        messageID: messageID
    ) }
}
