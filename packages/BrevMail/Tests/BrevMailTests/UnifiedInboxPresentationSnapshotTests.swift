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
import BrevDesign
@testable import BrevMail
import Foundation
import Testing

@Suite("Unified Inbox presentation snapshot")
struct UnifiedInboxPresentationSnapshotTests {
    @Test("collapsed and expanded selections are source-owned and capability gated", arguments: [true, false])
    func visibleThreadSelection(grouped: Bool) {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        func item(_ id: String, account: String = "personal", mailbox: String = "primary",
                  thread: String = "thread") -> UnifiedInboxItem {
            Self.item(accountID: account, mailboxID: mailbox, folder: folder, messageID: id,
                      subject: id, date: now, threadID: thread)
        }
        let parent = item("parent")
        let child = item("child")
        let foreign = item("child", account: "work")
        let otherMailbox = item("child", mailbox: "other")
        let otherThread = item("other", thread: "other-thread")
        let key = UnifiedInboxThreadGrouping.key(for: parent)
        let snapshot = UnifiedInboxPresentationSnapshot(
            visibleItems: [foreign, parent], pinnedMessageIDs: [], groupByDate: false, collapsedDateSectionIDs: [],
            threadCounts: grouped ? [key: 2] : [:], sourceItems: [parent, child, foreign, otherMailbox, otherThread]
        )
        func row(_ item: UnifiedInboxItem, expanded: Set<String> = []) -> String? {
            snapshot.selectedRowID(selectedMessageID: item.header.id, selectedSourceID: item.sourceID,
                                   expandedThreadIDs: expanded)
        }
        #expect(row(child) == (grouped ? parent.id : nil))
        #expect(snapshot.shortcutTarget(messageID: child.header.id, source: child.sourceID)?.id == (grouped ? child.id : nil))
        #expect(snapshot.shortcutTarget(messageID: foreign.header.id, source: foreign.sourceID)?.id == foreign.id)
        #expect(snapshot.shortcutTarget(messageID: otherMailbox.header.id, source: otherMailbox.sourceID) == nil)
        #expect(row(child, expanded: [key]) == (grouped ? child.id : nil))
        #expect(row(parent) == parent.id)
        #expect(row(parent, expanded: [key]) == parent.id)
        #expect(row(foreign, expanded: [key]) == foreign.id)
        #expect(row(otherMailbox) == nil)
        #expect(row(otherThread) == nil)
        #expect(snapshot.visibleBulkRowIDs(expandedThreadKeys: []) == [foreign.id, parent.id])
        let visible: Set<UnifiedInboxItem.ID> = grouped ? [foreign.id, parent.id, child.id] : [foreign.id, parent.id]
        #expect(snapshot.visibleBulkRowIDs(expandedThreadKeys: [key]) == visible)
        #expect(snapshot.bulkTargetIDs(for: [parent.id], expandedThreadKeys: [])
            == (grouped ? [parent.id, child.id] : [parent.id]))
        #expect(snapshot.bulkTargetIDs(for: [parent.id], expandedThreadKeys: [key]) == [parent.id])
        #expect(snapshot.bulkTargetIDs(for: [foreign.id], expandedThreadKeys: []) == [foreign.id])
        #expect(snapshot.selectedRowID(selectedMessageID: nil, selectedSourceID: parent.sourceID,
                                       expandedThreadIDs: []) == nil)
        #expect(snapshot.selectedRowID(selectedMessageID: child.header.id, selectedSourceID: nil,
                                       expandedThreadIDs: []) == nil)
    }

    @Test("unified selection uses displayed representative and rejects removed or date-hidden rows")
    func filteredSelectionRepresentative() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let first = Self.item(accountID: "personal", mailboxID: "primary", folder: folder,
                              messageID: "first", subject: "First", date: now, threadID: "thread")
        let second = Self.item(accountID: "personal", mailboxID: "primary", folder: folder,
                               messageID: "second", subject: "Second", date: now, threadID: "thread")
        let key = UnifiedInboxThreadGrouping.key(for: first)
        func row(visible: [UnifiedInboxItem], source: [UnifiedInboxItem], collapsed: Set<String> = [],
                 count: Int = 2, expanded: Set<String> = []) -> String? {
            let snapshot = UnifiedInboxPresentationSnapshot(
                visibleItems: visible, pinnedMessageIDs: [second.pinID], groupByDate: true,
                collapsedDateSectionIDs: collapsed, referenceDate: now,
                threadCounts: [key: count], sourceItems: source
            )
            return snapshot.selectedRowID(selectedMessageID: first.header.id, selectedSourceID: first.sourceID,
                                          expandedThreadIDs: expanded)
        }
        #expect(row(visible: [second], source: [first, second]) == second.id)
        #expect(row(visible: [first], source: [second, first]) == first.id)
        #expect(row(visible: [second], source: [first, second], collapsed: ["Pinned"]) == nil)
        let hidden = UnifiedInboxPresentationSnapshot(
            visibleItems: [second], pinnedMessageIDs: [second.pinID], groupByDate: true,
            collapsedDateSectionIDs: ["Pinned"], referenceDate: now,
            threadCounts: [key: 2], sourceItems: [first, second]
        )
        #expect(hidden.visibleBulkRowIDs(expandedThreadKeys: [key]).isEmpty)
        #expect(row(visible: [second], source: [second]) == nil)
        #expect(row(visible: [second, first], source: [first, second]) == first.id)
        #expect(row(visible: [second], source: [first, second], count: 1, expanded: [key]) == second.id)
    }

    @Test("keyboard and bulk selection follow displayed sections under a non-date sort",
          arguments: [false, true], [false, true])
    @MainActor
    func displayedDateRows(pinned: Bool, collapsed: Bool) {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let calendar = Calendar(identifier: .gregorian)
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        func item(_ id: String, daysAgo: Int, thread: String? = nil) -> UnifiedInboxItem {
            Self.item(accountID: "personal", mailboxID: "primary", folder: folder, messageID: id,
                      subject: id, date: now.addingTimeInterval(-Double(daysAgo) * 86400), threadID: thread)
        }
        let parent = item("a", daysAgo: 1)
        let older = item("b", daysAgo: 30)
        let today = item("c", daysAgo: 0)
        let child = item("reply", daysAgo: 2, thread: parent.header.threadID)
        let key = UnifiedInboxThreadGrouping.key(for: parent)
        let section = MessageListDateGrouping.sectionTitle(for: older.header.date, referenceDate: now, calendar: calendar)
        let snapshot = UnifiedInboxPresentationSnapshot(
            visibleItems: [parent, older, today], pinnedMessageIDs: pinned ? [today.pinID] : [],
            groupByDate: true, collapsedDateSectionIDs: collapsed ? [section] : [],
            referenceDate: now, calendar: calendar, threadCounts: [key: 2], sourceItems: [parent, older, today, child]
        )
        var expected = [parent.id]
        if !collapsed { expected.append(older.id) }
        if pinned { expected.insert(today.id, at: 0) } else { expected.append(today.id) }
        #expect(snapshot.dateSections.flatMap(\.visibleItems).map(\.id) == expected)
        #expect(snapshot.visibleBulkRowIDs(expandedThreadKeys: []) == Set(expected))
        #if os(macOS)
        #expect(snapshot.keyboardOrder(expandedThreadKeys: []).model.rows.map(\.id) == expected)
        #endif
        expected.insert(child.id, at: pinned ? 2 : 1)
        #expect(snapshot.visibleBulkRowIDs(expandedThreadKeys: [key]) == Set(expected))
        #if os(macOS)
        let expanded = snapshot.keyboardOrder(expandedThreadKeys: [key])
        #expect(expanded.model.rows.map(\.id) == expected)
        #expect(expanded.adjacent(to: parent.id, forward: true)?.id == child.id)
        #endif
    }

    @Test("date sections preserve source identity when message IDs collide")
    func dateSectionsPreserveSourceIdentityWhenMessageIDsCollide() throws {
        let referenceDate = Date(timeIntervalSince1970: 1_700_000_000)
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let personal = Self.item(
            accountID: "personal",
            mailboxID: "primary",
            folder: folder,
            messageID: "shared-provider-id",
            subject: "Personal message",
            date: referenceDate
        )
        let work = Self.item(
            accountID: "work",
            mailboxID: "primary",
            folder: folder,
            messageID: "shared-provider-id",
            subject: "Work message",
            date: referenceDate.addingTimeInterval(-60)
        )

        let snapshot = UnifiedInboxPresentationSnapshot(
            visibleItems: [personal, work],
            pinnedMessageIDsRaw: "",
            groupByDate: true,
            collapsedDateSectionIDs: [],
            referenceDate: referenceDate
        )
        let section = try #require(snapshot.dateSections.first)

        #expect(section.visibleItems.map(\.id) == [personal.id, work.id])
        #expect(section.visibleItems.map(\.header.subject) == ["Personal message", "Work message"])
        #expect(snapshot.visibleIndex(for: personal.id) == 0)
        #expect(snapshot.visibleIndex(for: work.id) == 1)
    }

    @Test("pinned IDs are parsed once and collapsed pinned sections hide their rows")
    func pinnedIDsAndCollapsedSectionsAreDerivedTogether() throws {
        let referenceDate = Date(timeIntervalSince1970: 1_700_000_000)
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let pinned = Self.item(
            accountID: "personal",
            mailboxID: "primary",
            folder: folder,
            messageID: "pinned",
            subject: "Pinned message",
            date: referenceDate
        )
        let regular = Self.item(
            accountID: "personal",
            mailboxID: "primary",
            folder: folder,
            messageID: "regular",
            subject: "Regular message",
            date: referenceDate.addingTimeInterval(-60)
        )

        let snapshot = UnifiedInboxPresentationSnapshot(
            visibleItems: [pinned, regular],
            pinnedMessageIDsRaw: pinned.pinID,
            groupByDate: true,
            collapsedDateSectionIDs: ["Pinned"],
            referenceDate: referenceDate
        )
        let pinnedSection = try #require(snapshot.dateSections.first)
        let regularSection = try #require(snapshot.dateSections.dropFirst().first)

        #expect(snapshot.pinnedMessageIDs == [pinned.pinID])
        #expect(pinnedSection.title == "Pinned")
        #expect(pinnedSection.totalCount == 1)
        #expect(pinnedSection.isCollapsed)
        #expect(pinnedSection.visibleItems.isEmpty)
        #expect(regularSection.visibleItems.map(\.id) == [regular.id])
    }

    @Test("wake date overrides group by the effective date without changing message timestamps")
    func wakeDateOverridesDriveUnifiedDateSections() throws {
        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        let oldDate = referenceDate.addingTimeInterval(-16 * 86400)
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let woken = Self.item(
            accountID: "personal",
            mailboxID: "primary",
            folder: folder,
            messageID: "woken",
            subject: "Woken message",
            date: oldDate
        )
        let sourceMessageID = SourceMessageID(sourceID: woken.sourceID, messageID: woken.header.id)
        let snapshot = UnifiedInboxPresentationSnapshot(
            visibleItems: [woken],
            pinnedMessageIDs: [],
            groupByDate: true,
            collapsedDateSectionIDs: [],
            referenceDate: referenceDate,
            effectiveDateOverrides: [sourceMessageID: referenceDate]
        )
        let section = try #require(snapshot.dateSections.first)

        #expect(section.title == "Today")
        #expect(section.visibleItems.map(\.id) == [woken.id])
        #expect(snapshot.visibleItems.first?.header.date == oldDate)
    }

    @Test("collapsed provider threads use visible wake priority without spreading RFC snooze state")
    func collapsedThreadWakePriorityIsAggregatedOnlyForDisplayedRows() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let wakeAt = now.addingTimeInterval(-1800)
        let newerWakeAt = now.addingTimeInterval(-300)
        let singletonWakeAt = now.addingTimeInterval(-900)
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let sourceA = MailSourceID(accountID: "personal", mailboxID: "primary")
        let sourceB = MailSourceID(accountID: "work", mailboxID: "primary")

        func item(
            sourceID: MailSourceID,
            id: String,
            rfcID: String,
            threadID: String,
            date: Date
        ) -> UnifiedInboxItem {
            UnifiedInboxItem(
                sourceID: sourceID,
                folder: folder,
                header: MessageHeader(
                    id: id,
                    threadID: threadID,
                    folderID: folder.id,
                    from: Correspondent(email: "sender@example.org"),
                    subject: id,
                    snippet: "",
                    date: date,
                    messageID: rfcID
                ),
                sourceTitle: sourceID.accountID,
                sourceSubtitle: "\(sourceID.accountID)@example.org",
                archiveFolder: nil
            )
        }

        let representative = item(
            sourceID: sourceA,
            id: "representative",
            rfcID: "representative@example.org",
            threadID: "provider-thread",
            date: now.addingTimeInterval(-600)
        )
        let wakeMember = item(
            sourceID: sourceA,
            id: "shared-provider-id",
            rfcID: "wake-member@example.org",
            threadID: "provider-thread",
            date: now.addingTimeInterval(-86400)
        )
        let sourceCollision = item(
            sourceID: sourceB,
            id: "shared-provider-id",
            rfcID: "foreign@example.org",
            threadID: "provider-thread",
            date: now.addingTimeInterval(-2400)
        )
        let newerWakeRepresentative = item(
            sourceID: sourceA,
            id: "newer-wake-representative",
            rfcID: "newer-wake-representative@example.org",
            threadID: "newer-wake-thread",
            date: now.addingTimeInterval(-100_000)
        )
        let newerWakeMember = item(
            sourceID: sourceA,
            id: "newer-wake-member",
            rfcID: "newer-wake-member@example.org",
            threadID: "newer-wake-thread",
            date: now.addingTimeInterval(-200_000)
        )
        let singleton = item(
            sourceID: sourceA,
            id: "singleton",
            rfcID: "singleton@example.org",
            threadID: "singleton-thread",
            date: now.addingTimeInterval(-300_000)
        )
        let ordinary = item(
            sourceID: sourceA,
            id: "ordinary",
            rfcID: "ordinary@example.org",
            threadID: "ordinary-thread",
            date: now.addingTimeInterval(-1200)
        )
        let pinned = item(
            sourceID: sourceA,
            id: "pinned",
            rfcID: "pinned@example.org",
            threadID: "pinned-thread",
            date: now.addingTimeInterval(-100_000)
        )
        let allVisibleItems = [
            representative, wakeMember, sourceCollision, ordinary, pinned,
            newerWakeRepresentative, newerWakeMember, singleton,
        ]
        let wakeMemberID = SourceMessageID(sourceID: sourceA, messageID: wakeMember.header.id)
        let representativeID = SourceMessageID(sourceID: sourceA, messageID: representative.header.id)
        let sourceCollisionID = SourceMessageID(sourceID: sourceB, messageID: sourceCollision.header.id)
        let individualWakeDates = MessageListSnoozeWakePolicy.effectiveDateOverrides(
            for: allVisibleItems.map { item in
                MessageListSnoozeWakeEntry(
                    sourceMessageID: SourceMessageID(sourceID: item.sourceID, messageID: item.header.id),
                    headerDate: item.header.date,
                    threadID: item.header.threadID,
                    header: item.header
                )
            },
            snoozes: [
                LocalMessageSnooze(
                    messageID: wakeMemberID,
                    wakeAt: wakeAt,
                    conversationMetadata: .init(rfcIdentifiers: ["wake-member@example.org"])
                ),
                LocalMessageSnooze(
                    messageID: SourceMessageID(sourceID: sourceA, messageID: newerWakeMember.header.id),
                    wakeAt: newerWakeAt,
                    conversationMetadata: .init(rfcIdentifiers: ["newer-wake-member@example.org"])
                ),
                LocalMessageSnooze(
                    messageID: SourceMessageID(sourceID: sourceA, messageID: singleton.header.id),
                    wakeAt: singletonWakeAt,
                    conversationMetadata: .init(rfcIdentifiers: ["singleton@example.org"])
                )
            ],
            now: now
        )
        let pinnedIDs: Set<MessageHeader.ID> = [pinned.pinID]
        let sortedItems = MessageListSortPolicy.sortedItems(
            allVisibleItems,
            by: .newestFirst,
            pinnedIDs: pinnedIDs,
            dateOverrides: individualWakeDates
        )
        let threadCounts = UnifiedInboxThreadGrouping.counts(for: sortedItems) { _ in true }
        let collapsedRows = UnifiedInboxThreadGrouping.sortedParents(
            from: sortedItems,
            counts: threadCounts,
            by: .newestFirst,
            pinnedIDs: pinnedIDs,
            effectiveDateOverrides: individualWakeDates
        )
        let snapshot = UnifiedInboxPresentationSnapshot(
            visibleItems: collapsedRows.items,
            pinnedMessageIDs: pinnedIDs,
            groupByDate: true,
            collapsedDateSectionIDs: [],
            referenceDate: now,
            threadCounts: threadCounts,
            sourceItems: allVisibleItems,
            effectiveDateOverrides: individualWakeDates,
            displayDateOverrides: collapsedRows.dateOverrides
        )
        let representativeThreadKey = UnifiedInboxThreadGrouping.key(for: representative)
        let sourceCollisionThreadKey = UnifiedInboxThreadGrouping.key(for: sourceCollision)

        #expect(snapshot.visibleItems.map(\.id) == [
            pinned.id,
            newerWakeMember.id,
            representative.id,
            singleton.id,
            ordinary.id,
            sourceCollision.id,
        ])
        #expect(individualWakeDates[wakeMemberID] == wakeAt)
        #expect(individualWakeDates[representativeID] == nil)
        #expect(individualWakeDates[sourceCollisionID] == nil)
        #expect(snapshot.itemsByThreadKey[representativeThreadKey]?.map(\.id) == [
            wakeMember.id,
            representative.id,
        ])
        #expect(snapshot.itemsByThreadKey[sourceCollisionThreadKey]?.map(\.id) == [sourceCollision.id])
        #expect(individualWakeDates[SourceMessageID(sourceID: sourceA, messageID: newerWakeRepresentative.header.id)] == nil)
        #expect(individualWakeDates[SourceMessageID(sourceID: sourceA, messageID: newerWakeMember.header.id)] == newerWakeAt)

        let senderSorted = MessageListSortPolicy.sortedItems(
            allVisibleItems,
            by: .sender,
            pinnedIDs: pinnedIDs
        )
        let senderCounts = UnifiedInboxThreadGrouping.counts(for: senderSorted) { _ in true }
        #expect(UnifiedInboxThreadGrouping.sortedParents(
            from: senderSorted,
            counts: senderCounts,
            by: .sender,
            pinnedIDs: pinnedIDs,
            effectiveDateOverrides: individualWakeDates
        ).items.map(\.id) == UnifiedInboxThreadGrouping.parents(from: senderSorted, counts: senderCounts).map(\.id))
    }

    @Test("unread and pinned tallies are derived over the source items")
    func derivesFolderStatsCountsOverSourceItems() {
        let referenceDate = Date(timeIntervalSince1970: 1_700_000_000)
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        var unread = Self.item(
            accountID: "personal", mailboxID: "primary", folder: folder,
            messageID: "unread", subject: "Unread", date: referenceDate
        )
        unread.header.isRead = false
        var read = Self.item(
            accountID: "personal", mailboxID: "primary", folder: folder,
            messageID: "read", subject: "Read", date: referenceDate
        )
        read.header.isRead = true
        var hidden = Self.item(
            accountID: "work", mailboxID: "primary", folder: folder,
            messageID: "hidden", subject: "Hidden", date: referenceDate
        )
        hidden.header.isRead = false
        let sourceItems = [unread, read, hidden]

        let snapshot = UnifiedInboxPresentationSnapshot(
            visibleItems: [unread, read],
            pinnedMessageIDs: [unread.pinID, hidden.pinID],
            groupByDate: false,
            collapsedDateSectionIDs: [],
            referenceDate: referenceDate,
            sourceItems: sourceItems
        )

        #expect(snapshot.unreadItemCount == 2)
        #expect(snapshot.pinnedItemCount == 2)
    }

    @Test("items group by thread key oldest to newest for expanded rows")
    @MainActor
    func groupsItemsByThreadKey() {
        let referenceDate = Date(timeIntervalSince1970: 1_700_000_000)
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let parent = Self.item(
            accountID: "personal", mailboxID: "primary", folder: folder,
            messageID: "parent", subject: "Parent", date: referenceDate,
            threadID: "thread-a"
        )
        let oldest = Self.item(
            accountID: "personal", mailboxID: "primary", folder: folder,
            messageID: "oldest", subject: "Oldest",
            date: referenceDate.addingTimeInterval(-3600),
            threadID: "thread-a"
        )
        // Same threadID on another source must land in its own bucket.
        let foreign = Self.item(
            accountID: "work", mailboxID: "primary", folder: folder,
            messageID: "foreign", subject: "Foreign", date: referenceDate,
            threadID: "thread-a"
        )

        let snapshot = UnifiedInboxPresentationSnapshot(
            visibleItems: [parent],
            pinnedMessageIDs: [],
            groupByDate: false,
            collapsedDateSectionIDs: [],
            referenceDate: referenceDate,
            sourceItems: [parent, oldest, foreign]
        )

        let threadKey = UnifiedInboxThreadGrouping.key(for: parent)
        let foreignKey = UnifiedInboxThreadGrouping.key(for: foreign)
        #expect(threadKey != foreignKey)
        #expect(snapshot.itemsByThreadKey[threadKey]?.map(\.id) == [oldest.id, parent.id])
        #expect(snapshot.itemsByThreadKey[foreignKey]?.map(\.id) == [foreign.id])
        // Reader navigation includes collapsed members in mailbox order, independently for each source.
        #expect(snapshot.navigationHeaders(for: parent.sourceID).map(\.id) == ["parent", "oldest"])
        #expect(snapshot.navigationHeaders(for: foreign.sourceID).map(\.id) == ["foreign"])
    }

    @Test("reading, flagging and previews patch All Inboxes to exactly what a rebuild gives", arguments: [true, false])
    @MainActor
    func metadataPatchMatchesRebuild(grouped: Bool) throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        // The same provider ID in two accounts must stay two messages.
        let items = (0 ..< 60).map { index in
            Self.item(accountID: index.isMultiple(of: 2) ? "personal" : "work", mailboxID: "primary", folder: folder,
                      messageID: "m-\(index / 2)", subject: "\(index)", date: now.addingTimeInterval(-Double(index) * 7200),
                      threadID: "t-\(index / 6)")
        }
        let pinned: Set<String> = [items[7].pinID]
        func build(_ items: [UnifiedInboxItem]) -> UnifiedInboxPresentationSnapshot {
            let sorted = MessageListSortPolicy.sortedItems(items, by: .newestFirst, pinnedIDs: pinned, dateOverrides: [:])
            let counts = grouped ? UnifiedInboxThreadGrouping.counts(for: sorted, isThreadedSource: { _ in true }) : [:]
            let rows = grouped ? UnifiedInboxThreadGrouping.sortedParents(
                from: sorted, counts: counts, by: .newestFirst, pinnedIDs: pinned, effectiveDateOverrides: [:]
            ).items : sorted
            return UnifiedInboxPresentationSnapshot(
                visibleItems: rows, pinnedMessageIDs: pinned, groupByDate: true, collapsedDateSectionIDs: ["Yesterday"],
                referenceDate: now, threadCounts: counts, sourceItems: items, eligibleItems: sorted
            )
        }
        let cache = UnifiedInboxPresentationSnapshotCache()
        let key = Self.cacheKey()
        var current = items
        let first = cache.snapshot(for: key, items: current) { build(current) }
        // Fill the lazy reader and keyboard caches, which the patch carries over.
        _ = first.navigationHeaders(for: items[0].sourceID)
        #if os(macOS)
        _ = first.keyboardOrder(expandedThreadKeys: [])
        #endif
        let edits: [(inout UnifiedInboxItem) -> Void] = [
            { $0.header.isRead.toggle() }, { $0.header.isFlagged.toggle(); $0.header.flagColor = .orange },
            { $0.header.snippet = "New preview" },
        ]
        for (step, index) in [0, 1, 7, 8, 31, 59].enumerated() {
            edits[step % edits.count](&current[index])
            let patched = cache.snapshot(for: key, items: current) {
                Issue.record("An edit that keeps the order must not rebuild the list")
                return build(current)
            }
            let rebuilt = build(current)
            #expect(patched.visibleItems == rebuilt.visibleItems)
            #expect(patched.dateSections == rebuilt.dateSections)
            #expect(patched.unreadItemCount == rebuilt.unreadItemCount)
            #expect(patched.pinnedItemCount == rebuilt.pinnedItemCount)
            #expect(patched.itemsByThreadKey.rows == rebuilt.itemsByThreadKey.rows)
            for item in current {
                let thread = UnifiedInboxThreadGrouping.key(for: item)
                #expect(patched.itemsByThreadKey[thread] == rebuilt.itemsByThreadKey[thread])
                #expect(patched.visibleIndex(for: item.id) == rebuilt.visibleIndex(for: item.id))
                #expect(patched.shortcutTarget(messageID: item.header.id, source: item.sourceID)
                    == rebuilt.shortcutTarget(messageID: item.header.id, source: item.sourceID))
            }
            for source in Set(current.map(\.sourceID)) {
                #expect(patched.navigationHeaders(for: source) == rebuilt.navigationHeaders(for: source))
            }
            #if os(macOS)
            let order = patched.keyboardOrder(expandedThreadKeys: [])
            let expected = rebuilt.keyboardOrder(expandedThreadKeys: [])
            #expect(order.model.rows.map(\.id) == expected.model.rows.map(\.id))
            for item in current {
                #expect(order.item(for: item.id) == expected.item(for: item.id))
            }
            #endif
        }
    }

    @Test("a partly accepted bulk change keeps only the confirmed messages of its group")
    func partialGroup() throws {
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let items = ["a", "b", "c"].map {
            Self.item(accountID: "personal", mailboxID: "primary", folder: folder, messageID: $0, subject: $0, date: .now)
        }
        let group = try #require(UnifiedInboxMutationGroup.ordered(items).first)
        let confirmed = try #require(group.containing(only: ["c", "a", "elsewhere"]))
        #expect(confirmed.messageIDs == ["a", "c"])
        #expect(confirmed.sourceID == group.sourceID)
        #expect(group.containing(only: ["elsewhere"]) == nil)
    }

    @Test("All Inboxes rebuilds when an edit can change which rows are listed or their order")
    func structuralEditsRebuild() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let item = Self.item(accountID: "personal", mailboxID: "primary", folder: folder, messageID: "a", subject: "A", date: now)
        var read = item
        read.header.isRead.toggle()
        var flagged = item
        flagged.header.isFlagged.toggle()
        var preview = item
        preview.header.snippet = "Changed"
        var labeled = item
        labeled.header.labels = ["Important"]
        let later = Self.item(accountID: "personal", mailboxID: "primary", folder: folder, messageID: "a", subject: "A",
                              date: now.addingTimeInterval(1))
        let plain = Self.cacheKey()
        let cases: [(UnifiedInboxPresentationSnapshotCache.Key, [UnifiedInboxItem])] = [
            (Self.cacheKey(filter: .init(activeFilters: [.unread])), [read]),
            (Self.cacheKey(sort: .unreadFirst), [read]),
            (Self.cacheKey(filter: .init(activeFilters: [.flagged])), [flagged]),
            (Self.cacheKey(sort: .flaggedFirst), [flagged]),
            (Self.cacheKey(category: .primary), [preview]),
            (plain, [labeled]), (plain, [later]), (plain, []), (plain, [item, later]),
        ]
        for (key, changed) in cases {
            let cache = UnifiedInboxPresentationSnapshotCache()
            var builds = 0
            for items in [[item], changed] {
                _ = cache.snapshot(for: key, items: items) {
                    builds += 1
                    return UnifiedInboxPresentationSnapshot(
                        visibleItems: Array(items.prefix(1)), pinnedMessageIDs: [], groupByDate: false,
                        collapsedDateSectionIDs: []
                    )
                }
            }
            #expect(builds == 2)
        }
    }

    private static func cacheKey(
        filter: MailboxFilterQuery = .none,
        sort: MailboxSortOrder = .newestFirst,
        category: InboxCategory = .all
    ) -> UnifiedInboxPresentationSnapshotCache.Key {
        UnifiedInboxPresentationSnapshotCache.Key(
            pinnedMessageIDsRaw: "", groupByDate: true, collapsedDateSectionIDs: [], groupByThread: true,
            activeInboxCategory: category, inboxClassificationModeRaw: "", workflowVisibilityMode: .active,
            workflowState: .defaults, mailboxFilter: filter, savedSearchQuery: nil, mailboxSortOrder: sort,
            temporalInvalidationKey: .init(expiredSnoozeCount: 0, lastWeekIncludedCount: 0),
            calendarDay: Date(timeIntervalSince1970: 1_700_000_000), calendarIdentifier: .gregorian,
            calendarTimeZoneIdentifier: "UTC", localeIdentifier: "en_US_POSIX"
        )
    }

    private static func item(
        accountID: String,
        mailboxID: String,
        folder: Folder,
        messageID: String,
        subject: String,
        date: Date,
        threadID: String? = nil
    ) -> UnifiedInboxItem {
        UnifiedInboxItem(
            sourceID: MailSourceID(accountID: accountID, mailboxID: mailboxID),
            folder: folder,
            header: MessageHeader(
                id: messageID,
                threadID: threadID ?? messageID,
                folderID: folder.id,
                from: Correspondent(email: "sender@example.org"),
                subject: subject,
                snippet: "Preview",
                date: date
            ),
            sourceTitle: accountID,
            sourceSubtitle: "\(accountID)@example.org",
            archiveFolder: nil
        )
    }
}
