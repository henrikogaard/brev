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

@Suite("SenderContextModel")
struct SenderContextModelTests {
    @Test("builder uses selected sender identity and contact name")
    func builderUsesSelectedSenderIdentityAndContactName() {
        let selected = Self.makeHeader(
            id: "selected",
            fromName: "Ada Lovelace",
            fromEmail: "ada@example.com",
            subject: "Selected",
            date: Self.date(day: 5)
        )

        let snapshot = SenderContextSnapshotBuilder.make(
            from: selected,
            matchingHeaders: [selected],
            contactDisplayName: "Ada",
            folderNameByID: [:]
        )

        #expect(
            snapshot.identity == SenderContextIdentity(
                email: "ada@example.com",
                displayName: "Ada Lovelace",
                contactDisplayName: "Ada"
            )
        )
    }

    @Test("builder sorts recent headers by date, caps to eight, and normalizes blank subjects")
    func builderSortsCapsAndNormalizesRecentItems() {
        let selected = Self.makeHeader(
            id: "selected",
            fromName: "Ada Lovelace",
            fromEmail: "ada@example.com",
            subject: "Selected",
            date: Self.date(day: 10),
            folderID: "archive"
        )
        let olderBlank = Self.makeHeader(
            id: "m-1",
            fromName: "Ada Lovelace",
            fromEmail: "ada@example.com",
            subject: "   ",
            date: Self.date(day: 1),
            folderID: "archive"
        )
        let newest = Self.makeHeader(
            id: "m-9",
            fromName: "Ada Lovelace",
            fromEmail: "ada@example.com",
            subject: "Newest",
            date: Self.date(day: 9),
            folderID: "inbox"
        )
        let middle = Self.makeHeader(
            id: "m-5",
            fromName: "Ada Lovelace",
            fromEmail: "ada@example.com",
            subject: "Middle",
            date: Self.date(day: 5),
            folderID: "sent"
        )
        let headers = [
            olderBlank,
            Self.makeHeader(
                id: "m-2",
                fromName: "Ada Lovelace",
                fromEmail: "ada@example.com",
                subject: "Two",
                date: Self.date(day: 2),
                folderID: "inbox"
            ),
            Self.makeHeader(
                id: "m-3",
                fromName: "Ada Lovelace",
                fromEmail: "ada@example.com",
                subject: "Three",
                date: Self.date(day: 3),
                folderID: "inbox"
            ),
            Self.makeHeader(
                id: "m-4",
                fromName: "Ada Lovelace",
                fromEmail: "ada@example.com",
                subject: "Four",
                date: Self.date(day: 4),
                folderID: "archive"
            ),
            middle,
            Self.makeHeader(
                id: "m-6",
                fromName: "Ada Lovelace",
                fromEmail: "ada@example.com",
                subject: "Six",
                date: Self.date(day: 6),
                folderID: "sent"
            ),
            Self.makeHeader(
                id: "m-7",
                fromName: "Ada Lovelace",
                fromEmail: "ada@example.com",
                subject: "Seven",
                date: Self.date(day: 7),
                folderID: "drafts"
            ),
            Self.makeHeader(
                id: "m-8",
                fromName: "Ada Lovelace",
                fromEmail: "ada@example.com",
                subject: "Eight",
                date: Self.date(day: 8),
                folderID: "drafts"
            ),
            newest,
            selected,
        ]

        let snapshot = SenderContextSnapshotBuilder.make(
            from: selected,
            matchingHeaders: headers,
            contactDisplayName: nil,
            folderNameByID: [
                "archive": "Archive",
                "drafts": "Drafts",
                "inbox": "Inbox",
                "sent": "Sent",
            ]
        )

        #expect(snapshot.recent.count == 8)
        #expect(
            snapshot.recent.map(\.id) == [
                "selected",
                "m-9",
                "m-8",
                "m-7",
                "m-6",
                "m-5",
                "m-4",
                "m-3",
            ]
        )
        #expect(snapshot.recent[0].folderName == "Archive")
        #expect(snapshot.recent[1].folderName == "Inbox")
        #expect(snapshot.recent[4].folderName == "Sent")
        #expect(snapshot.recent.allSatisfy { $0.sourceID == nil })

        let blankSubjectSnapshot = SenderContextSnapshotBuilder.make(
            from: selected,
            matchingHeaders: [olderBlank],
            contactDisplayName: nil,
            folderNameByID: ["archive": "Archive"]
        )
        #expect(blankSubjectSnapshot.recent.map(\.subject) == ["(no subject)"])
    }

    @Test("builder computes count and seen range from the full matching set")
    func builderComputesCountAndSeenRangeFromFullMatchingSet() {
        let selected = Self.makeHeader(
            id: "selected",
            fromName: "Ada Lovelace",
            fromEmail: "ada@example.com",
            subject: "Selected",
            date: Self.date(day: 10)
        )
        let headers = (1 ... 10).map { day in
            Self.makeHeader(
                id: "m-\(day)",
                fromName: "Ada Lovelace",
                fromEmail: "ada@example.com",
                subject: "Message \(day)",
                date: Self.date(day: day)
            )
        } + [selected]

        let snapshot = SenderContextSnapshotBuilder.make(
            from: selected,
            matchingHeaders: headers,
            contactDisplayName: nil,
            folderNameByID: [:]
        )

        #expect(snapshot.messageCount == 11)
        #expect(snapshot.firstSeen == Self.date(day: 1))
        #expect(snapshot.lastSeen == Self.date(day: 10))
    }

    #if os(macOS)
    @Test("a snapshot cached for one message lists the sender's others when another is opened (#405)")
    func cachedSnapshotFollowsTheOpenMessage() {
        let first = Self.makeHeader(
            id: "a", fromName: "Ada Lovelace", fromEmail: "ada@example.com", subject: "First", date: Self.date(day: 3)
        )
        let second = Self.makeHeader(
            id: "b", fromName: "Ada Lovelace", fromEmail: "ada@example.com", subject: "Second", date: Self.date(day: 2)
        )
        let third = Self.makeHeader(
            id: "c", fromName: "Ada Lovelace", fromEmail: "ada@example.com", subject: "Third", date: Self.date(day: 1)
        )
        // Built while A was open, then served from the per-sender cache for B.
        let cached = SenderContextSnapshotBuilder.make(
            from: first,
            matchingHeaders: [first, second, third],
            contactDisplayName: nil,
            folderNameByID: [:],
            recentLimit: SenderContextRecentPolicy.storedLimit
        )
        let servedForSecond = cached.replacingSelectedIdentity(second)

        #expect(SenderContextRecentPolicy.visible(cached.recent, openMessageID: first.id).map(\.id) == ["b", "c"])
        #expect(
            SenderContextRecentPolicy.visible(servedForSecond.recent, openMessageID: second.id).map(\.id)
                == ["a", "c"]
        )
    }
    #endif

    @Test("builder retains the full header on recent items for zero-flash navigation")
    func builderRetainsFullHeaderOnRecentItems() {
        let selected = Self.makeHeader(
            id: "m-2",
            fromName: "GitHub",
            fromEmail: "noreply@github.com",
            subject: "Repository transfer (divetools)",
            date: Self.date(day: 2),
            folderID: "INBOX"
        )
        let earlier = Self.makeHeader(
            id: "m-1",
            fromName: "GitHub",
            fromEmail: "noreply@github.com",
            subject: "Repository transfer (catchlog)",
            date: Self.date(day: 1),
            folderID: "INBOX"
        )

        let snapshot = SenderContextSnapshotBuilder.make(
            from: selected,
            matchingHeaders: [selected, earlier],
            contactDisplayName: nil,
            folderNameByID: ["INBOX": "Inbox"]
        )

        #expect(snapshot.recent.first { $0.id == earlier.id }?.header == earlier)
    }

    @Test("opening an earlier mail from the right sidebar preserves headers and reader selection")
    @MainActor
    func openContextMessagePreservesReaderAndHeaders() {
        let sourceID = MailSourceID(accountID: "acct-1", mailboxID: "primary")
        let latest = MessageHeader(
            id: "m-latest",
            threadID: "thread-shared",
            folderID: "INBOX",
            from: Correspondent(name: "GitHub", email: "noreply@github.com"),
            subject: "Repository transfer (divetools)",
            snippet: "Latest message",
            date: Self.date(day: 5)
        )
        let earlierInSameFolder = MessageHeader(
            id: "m-earlier",
            threadID: "thread-shared",
            folderID: "INBOX",
            from: Correspondent(name: "GitHub", email: "noreply@github.com"),
            subject: "Repository transfer (catchlog)",
            snippet: "Earlier message in same folder",
            date: Self.date(day: 4)
        )
        let offPageInSameFolder = Self.makeHeader(
            id: "m-old-inbox",
            fromName: "GitHub",
            fromEmail: "noreply@github.com",
            subject: "Old inbox alert",
            date: Self.date(day: 1),
            folderID: "INBOX"
        )
        let archived = Self.makeHeader(
            id: "m-archived",
            fromName: "GitHub",
            fromEmail: "noreply@github.com",
            subject: "Archived notification",
            date: Self.date(day: 2),
            folderID: "Archive"
        )

        // 1. Same physical folder: clicking an earlier mail keeps headers intact and updates reader.
        let sameFolderNav = MailNavigationState()
        sameFolderNav.selectMessage(latest, in: sourceID, headers: [latest, earlierInSameFolder])
        let initialReload = sameFolderNav.reloadRequestID
        sameFolderNav.openContextMessage(
            folderID: earlierInSameFolder.folderID,
            in: sourceID,
            messageID: earlierInSameFolder.id,
            resolvedHeader: earlierInSameFolder
        )
        #expect(sameFolderNav.selectedFolderID == "INBOX")
        #expect(sameFolderNav.selectedMessageID == earlierInSameFolder.id)
        #expect(sameFolderNav.readerExpansionSelectionID == earlierInSameFolder.id)
        #expect(sameFolderNav.selectedHeader == earlierInSameFolder)
        #expect(sameFolderNav.currentFolderHeaders.count == 2)
        #expect(sameFolderNav.reloadRequestID == initialReload)

        // 2. Same physical folder, off-page older mail: appends header without wiping visible list.
        sameFolderNav.openContextMessage(
            folderID: offPageInSameFolder.folderID,
            in: sourceID,
            messageID: offPageInSameFolder.id,
            resolvedHeader: offPageInSameFolder
        )
        #expect(sameFolderNav.selectedMessageID == offPageInSameFolder.id)
        #expect(sameFolderNav.selectedHeader == offPageInSameFolder)
        #expect(sameFolderNav.currentFolderHeaders.count == 3)
        sameFolderNav.replaceCurrentFolderHeaders([latest, earlierInSameFolder], selectFirstIfNeeded: true)
        #expect(sameFolderNav.selectedHeader == offPageInSameFolder)

        // 3. Different folder (Inbox -> Archive): switches folder, keeps header immediately & across reload.
        sameFolderNav.openContextMessage(
            folderID: archived.folderID,
            in: sourceID,
            messageID: archived.id,
            resolvedHeader: archived
        )
        #expect(sameFolderNav.selectedFolderID == "Archive")
        #expect(sameFolderNav.selectedMessageID == archived.id)
        #expect(sameFolderNav.selectedHeader == archived)
        #expect(sameFolderNav.reloadRequestID == initialReload + 1)
        sameFolderNav.replaceCurrentFolderHeaders([offPageInSameFolder], selectFirstIfNeeded: true)
        #expect(sameFolderNav.selectedHeader == archived)

        // 4. All Inboxes: clicking another already-loaded Inbox message stays in All Inboxes.
        let unifiedNav = MailNavigationState()
        unifiedNav.selectUnifiedInbox()
        unifiedNav.selectMessage(latest, in: sourceID, headers: [latest, earlierInSameFolder])
        #expect(unifiedNav.isUnifiedInboxSelected)
        unifiedNav.openContextMessage(
            folderID: earlierInSameFolder.folderID,
            in: sourceID,
            messageID: earlierInSameFolder.id,
            resolvedHeader: earlierInSameFolder
        )
        #expect(unifiedNav.isUnifiedInboxSelected)
        #expect(unifiedNav.selectedHeader == earlierInSameFolder)

        // 5. Single-account mode (sourceID == nil) switching folders updates selectedFolderID.
        let singleAccountNav = MailNavigationState(
            selectedSourceID: nil,
            selectedFolderID: "INBOX",
            selectedMessageID: latest.id,
            currentFolderHeaders: [latest]
        )
        singleAccountNav.openContextMessage(
            folderID: archived.folderID,
            in: nil,
            messageID: archived.id,
            resolvedHeader: archived
        )
        #expect(singleAccountNav.selectedFolderID == "Archive")
        #expect(singleAccountNav.selectedHeader == archived)

        // 6. Uncached fallback on the same folder forces a reload instead of stalling empty.
        let uncachedNav = MailNavigationState()
        uncachedNav.selectMessage(latest, in: sourceID, headers: [latest])
        let beforeUncachedReload = uncachedNav.reloadRequestID
        uncachedNav.openContextMessage(
            folderID: "INBOX",
            in: sourceID,
            messageID: "m-uncached",
            resolvedHeader: nil
        )
        #expect(uncachedNav.selectedMessageID == "m-uncached")
        #expect(uncachedNav.reloadRequestID == beforeUncachedReload + 1)
    }

    @Test("recent items expose unread state from their attached header")
    func recentItemsExposeUnreadState() {
        let unreadHeader = MessageHeader(
            id: "u1",
            threadID: "t1",
            folderID: "INBOX",
            from: Correspondent(email: "ada@example.com"),
            subject: "Unread update",
            snippet: "Hello",
            date: Self.date(day: 2),
            isRead: false
        )
        let readHeader = MessageHeader(
            id: "r1",
            threadID: "t2",
            folderID: "INBOX",
            from: Correspondent(email: "ada@example.com"),
            subject: "Read update",
            snippet: "Hello",
            date: Self.date(day: 1),
            isRead: true
        )
        let unreadItem = SenderContextRecentItem(
            id: unreadHeader.id,
            folderID: unreadHeader.folderID,
            subject: unreadHeader.subject,
            date: unreadHeader.date,
            folderName: "Inbox",
            sourceID: nil,
            header: unreadHeader
        )
        let readItem = SenderContextRecentItem(
            id: readHeader.id,
            folderID: readHeader.folderID,
            subject: readHeader.subject,
            date: readHeader.date,
            folderName: "Inbox",
            sourceID: nil,
            header: readHeader
        )
        let headerlessItem = SenderContextRecentItem(
            id: "h0",
            folderID: "INBOX",
            subject: "Legacy",
            date: Self.date(day: 1),
            folderName: "Inbox",
            sourceID: nil
        )
        #expect(unreadItem.isUnread)
        #expect(!readItem.isUnread)
        #expect(!headerlessItem.isUnread)
    }

    private static func makeHeader(
        id: String,
        fromName: String,
        fromEmail: String,
        subject: String,
        date: Date,
        folderID: String = "inbox"
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: "thread-\(id)",
            folderID: folderID,
            from: Correspondent(name: fromName, email: fromEmail),
            subject: subject,
            snippet: "Preview for \(id)",
            date: date
        )
    }

    private static func date(day: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(day * 86400))
    }
}
