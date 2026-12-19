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
import UniformTypeIdentifiers

@Suite("Message drag payload")
struct MessageDragPayloadTests {
    @Test("DraggableMessageID exports plain text accepted by FolderSidebar string drop destinations")
    func draggableMessageIDExportsPlainTextAcceptedByDropRouting() async throws {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let otherSourceID = MailSourceID(accountID: "account", mailboxID: "other")
        let payload = DraggableMessageID(
            ids: ["message-1", "message-2"],
            sourceID: sourceID,
            folderID: "inbox"
        )

        let provider = NSItemProvider()
        provider.register(payload)
        let representation: String = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadTransferable(type: String.self) { result in
                continuation.resume(with: result)
            }
        }

        let route = MessageDropRoutingPolicy.route(
            [representation],
            destinationSourceID: sourceID,
            selectedSourceID: nil
        )
        let rejectedCrossSource = MessageDropRoutingPolicy.route(
            [representation],
            destinationSourceID: otherSourceID,
            selectedSourceID: nil
        )

        #expect(route == .source(
            sourceID: sourceID,
            messageIDs: ["message-1", "message-2"],
            sourceFolderID: "inbox"
        ))
        #expect(rejectedCrossSource == nil)
    }

    @Test("DraggableMessageID without source routes as plain or matches selected source while keeping folderID")
    func draggableMessageIDWithoutSourceRoutesCleanly() async throws {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let otherSourceID = MailSourceID(accountID: "account", mailboxID: "other")
        let payload = DraggableMessageID(ids: ["message-1"], sourceID: nil, folderID: "promotions")

        let provider = NSItemProvider()
        provider.register(payload)
        let representation: String = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadTransferable(type: String.self) { result in
                continuation.resume(with: result)
            }
        }

        let plainRoute = MessageDropRoutingPolicy.route(
            [representation],
            destinationSourceID: nil,
            selectedSourceID: nil
        )
        let sourceRoute = MessageDropRoutingPolicy.route(
            [representation],
            destinationSourceID: sourceID,
            selectedSourceID: sourceID
        )
        let rejectedCrossSource = MessageDropRoutingPolicy.route(
            [representation],
            destinationSourceID: otherSourceID,
            selectedSourceID: sourceID
        )

        #expect(plainRoute == .plain(messageIDs: ["message-1"], sourceFolderID: "promotions"))
        #expect(sourceRoute == .source(sourceID: sourceID, messageIDs: ["message-1"], sourceFolderID: "promotions"))
        #expect(rejectedCrossSource == nil)
    }

    @Test("UnifiedInboxItem drag representation preserves owning folder for drop routing")
    func unifiedInboxItemDragRepresentationPreservesFolderID() {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "private")
        let inbox = Folder(id: "private-inbox", name: "Inbox", role: .inbox)
        let header = MessageHeader(
            id: "msg-42",
            threadID: "thread-42",
            folderID: inbox.id,
            from: Correspondent(name: "Alice", email: "alice@example.org"),
            subject: "Subject",
            snippet: "Preview",
            date: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let item = UnifiedInboxItem(
            sourceID: sourceID,
            folder: inbox,
            header: header,
            sourceTitle: "Private",
            sourceSubtitle: "bob@example.org",
            archiveFolder: Folder(id: "archive", name: "Archive", role: .archive)
        )

        let route = MessageDropRoutingPolicy.route(
            [item.dragRepresentation],
            destinationSourceID: sourceID,
            selectedSourceID: nil
        )

        #expect(route == .source(
            sourceID: sourceID,
            messageIDs: ["msg-42"],
            sourceFolderID: "private-inbox"
        ))
    }

    @Test("MessageDropSourceFolderPolicy resolves owning folder when All Inboxes has no selection or another source is open")
    func sourceFolderPolicyResolvesOriginatingFolderAcrossSelectionStates() {
        let account = BrevAccount.preview
        let privateMailbox = Mailbox(id: "private", email: "private@example.org", displayName: "Private", isPrimary: true)
        let workMailbox = Mailbox(id: "work", email: "work@example.org", displayName: "Work")
        let privateSource = MailSourceID(accountID: account.id, mailboxID: privateMailbox.id)
        let workSource = MailSourceID(accountID: account.id, mailboxID: workMailbox.id)

        let privateInbox = Folder(id: "private-inbox", name: "Inbox", role: .inbox)
        let privatePromotions = Folder(id: "private-promotions", name: "Promotions", role: .custom)
        let workInbox = Folder(id: "work-inbox", name: "Inbox", role: .inbox)

        let sections = [
            MailSourceSection(
                id: privateSource,
                account: account,
                mailbox: privateMailbox,
                folders: [privateInbox, privatePromotions]
            ),
            MailSourceSection(
                id: workSource,
                account: account,
                mailbox: workMailbox,
                folders: [workInbox]
            )
        ]

        // All Inboxes open with no row selected (`selectedFolder == nil`).
        let noSelectionResolved = MessageDropSourceFolderPolicy.resolve(
            sourceID: privateSource,
            sourceFolderID: privateInbox.id,
            selectedFolder: nil,
            selectedSourceID: nil,
            isUnifiedInboxSelected: true,
            sourceSections: sections,
            fallbackFolders: []
        )
        #expect(noSelectionResolved == privateInbox)

        // All Inboxes open with a Work row selected while dragging an unselected Private row.
        let crossSelectionResolved = MessageDropSourceFolderPolicy.resolve(
            sourceID: privateSource,
            sourceFolderID: privateInbox.id,
            selectedFolder: workInbox,
            selectedSourceID: workSource,
            isUnifiedInboxSelected: true,
            sourceSections: sections,
            fallbackFolders: []
        )
        #expect(crossSelectionResolved == privateInbox)

        // Legacy All Inboxes payload without explicit sourceFolderID still resolves owning source's inbox.
        let legacyUnifiedResolved = MessageDropSourceFolderPolicy.resolve(
            sourceID: privateSource,
            sourceFolderID: nil,
            selectedFolder: nil,
            selectedSourceID: nil,
            isUnifiedInboxSelected: true,
            sourceSections: sections,
            fallbackFolders: []
        )
        #expect(legacyUnifiedResolved == privateInbox)

        // Non-unified drop with mismatched selection and no explicit folder ID is rejected rather than misrouted.
        let crossSourceLegacyRejected = MessageDropSourceFolderPolicy.resolve(
            sourceID: privateSource,
            sourceFolderID: nil,
            selectedFolder: workInbox,
            selectedSourceID: workSource,
            isUnifiedInboxSelected: false,
            sourceSections: sections,
            fallbackFolders: []
        )
        #expect(crossSourceLegacyRejected == nil)
    }

    @Test("source message payloads round trip through a string representation")
    func sourceMessagePayloadsRoundTrip() throws {
        let payload = SourceMessageDragPayload(
            sourceID: MailSourceID(accountID: "account", mailboxID: "mailbox"),
            messageID: "message-1"
        )

        let decoded = try #require(SourceMessageDragPayload(encodedRepresentation: payload.encodedRepresentation))

        #expect(decoded == payload)
    }

    @Test("plain message ids remain supported for legacy single-source drops")
    func plainMessageIDsRemainSupported() {
        let route = MessageDropRoutingPolicy.route(
            ["message-1", "message-2"],
            destinationSourceID: nil,
            selectedSourceID: nil
        )

        #expect(route == .plain(messageIDs: ["message-1", "message-2"]))
    }

    @Test("source payloads route only when dropped on their owning source")
    func sourcePayloadsRouteOnlyToOwningSource() {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let otherSourceID = MailSourceID(accountID: "account", mailboxID: "other")
        let payload = SourceMessageDragPayload(
            sourceID: sourceID,
            messageID: "message-1"
        )

        let route = MessageDropRoutingPolicy.route(
            [payload.encodedRepresentation],
            destinationSourceID: sourceID,
            selectedSourceID: nil
        )
        let rejectedRoute = MessageDropRoutingPolicy.route(
            [payload.encodedRepresentation],
            destinationSourceID: otherSourceID,
            selectedSourceID: nil
        )

        #expect(route == .source(sourceID: sourceID, messageIDs: ["message-1"]))
        #expect(rejectedRoute == nil)
    }

    @Test("plain source-tree drops use the selected source as the owner")
    func plainSourceTreeDropsUseSelectedSourceAsOwner() {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let route = MessageDropRoutingPolicy.route(
            ["message-1"],
            destinationSourceID: sourceID,
            selectedSourceID: sourceID
        )

        #expect(route == .source(sourceID: sourceID, messageIDs: ["message-1"]))
    }

    @Test("plain source-tree drops are rejected when selection belongs to another source")
    func plainSourceTreeDropsRejectCrossSourceSelection() {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let otherSourceID = MailSourceID(accountID: "account", mailboxID: "other")
        let route = MessageDropRoutingPolicy.route(
            ["message-1"],
            destinationSourceID: otherSourceID,
            selectedSourceID: sourceID
        )

        #expect(route == nil)
    }
}
