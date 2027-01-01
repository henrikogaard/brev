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
import BrevSettings
import Foundation
import Testing

@Suite("Message list presentation snapshot")
struct MessageListPresentationSnapshotTests {
    private struct Row: Identifiable {
        let id: String
    }

    private struct Section: Identifiable {
        let id: Int
        let rows: [Row]
    }

    @Test("a deep list stays bounded in both directions and keeps the full keyboard range", arguments: [false, true])
    func bidirectionalWindow(grouped: Bool) throws {
        let rows = (0 ..< 10000).map { Row(id: String($0)) }
        let groups = grouped ? stride(from: 0, to: rows.count, by: 1000).map {
            Section(id: $0, rows: Array(rows[$0 ..< $0 + 1000]))
        } : []
        func makeWindow(start: MessageListWindowStart?) -> MessageListWindow<Section, Row> {
            MessageListWindow(rows: rows, sections: groups, members: \.rows, start: start)
        }
        var window = makeWindow(start: nil)
        for forward in [true, false] {
            var traversed = Set<String>()
            let step = MessageListViewport.capacity / 3
            for _ in 0 ... rows.count / step {
                let rendered = grouped ? window.groups.flatMap(\.rows) : window.rows
                try #require(rendered.count == MessageListViewport.capacity)
                #expect(rendered.map(\.id) == rows[window.bounds].map(\.id))
                traversed.formUnion(rendered.map(\.id))
                if !(forward ? window.hasOlder : window.hasNewer) { break }
                let next = makeWindow(start: window.start(movingForward: forward))
                try #require(next.bounds.overlaps(window.bounds))
                let distance = next.bounds.lowerBound - window.bounds.lowerBound
                try #require(forward ? distance > 0 : distance < 0)
                #expect(abs(distance) <= step)
                window = next
            }
            #expect(traversed.count == rows.count)
        }
        let last = try #require(window.index(of: "9999"))
        let jumped = makeWindow(start: window.start(at: last - MessageListViewport.capacity / 2))
        #expect(jumped.bounds.contains(last))
    }

    @Test("a deep window with a collapsed section verifies one anchor ID on a tail load")
    func deepWindowAnchorCost() throws {
        struct TrackedRow: Identifiable {
            let value: Int
            let read: () -> Void
            var id: String {
                read()
                return String(value)
            }
        }
        struct Group: Identifiable {
            let id: Int
            let rows: [TrackedRow]
        }
        var reads = 0
        let rows = (0 ..< 10200).map { TrackedRow(value: $0) { reads += 1 } }
        func makeWindow(count: Int, start: MessageListWindowStart?) -> MessageListWindow<Group, TrackedRow> {
            let groups = [
                Group(id: 0, rows: Array(rows.prefix(1000))),
                Group(id: 1, rows: []),
                Group(id: 2, rows: Array(rows[2000 ..< count]))
            ]
            return MessageListWindow(rows: Array(rows.prefix(count)), sections: groups, members: \.rows, start: start)
        }
        let start = try #require(makeWindow(count: 10000, start: nil).start(at: 8000))
        #expect(start.id == "9000")
        reads = 0
        let updated = makeWindow(count: 10200, start: start)
        #expect(updated.bounds.lowerBound == 8000)
        #expect(reads == 1)
    }

    @Test("a prepend preserves the start identity and a collapsed section keeps its disclosure")
    func prependedWindow() {
        let rows = (0 ..< 1000).map { Row(id: String($0)) }
        let inserted = [Row(id: "new")] + rows
        let groups = [
            Section(id: 1, rows: Array(inserted.prefix(400))),
            Section(id: 2, rows: []),
            Section(id: 3, rows: Array(inserted.dropFirst(400)))
        ]
        let original = MessageListWindow<Section, Row>(rows: rows, sections: [], members: \.rows, start: nil)
        let window = MessageListWindow(rows: inserted, sections: groups, members: \.rows, start: original.start(at: 100))
        #expect(window.groups.map(\.id) == [1, 2, 3])
        #expect(window.groups.first?.rows.first?.id == "100")
        #expect(window.bounds.lowerBound == 101)
    }

    @Test("removing a deep window's first row keeps its neighbors until a scope reset", arguments: [false, true])
    @MainActor
    func removedWindowStart(grouped: Bool) throws {
        let rows = (0 ..< 10000).map { Row(id: String($0)) }
        let viewport = MessageListViewport()
        func makeWindow(_ rows: [Row]) -> MessageListWindow<Section, Row> {
            let groups = grouped ? [
                Section(id: 1, rows: Array(rows.prefix(4200))),
                Section(id: 2, rows: Array(rows.dropFirst(4200)))
            ] : []
            return MessageListWindow(rows: rows, sections: groups, members: \.rows, start: viewport.start)
        }
        let start = try #require(makeWindow(rows).start(at: 8000))
        viewport.move(to: start)
        var changed = rows
        changed.remove(at: 8000)
        changed.insert(contentsOf: [Row(id: "newer"), Row(id: "new")], at: 0)
        let following = makeWindow(changed)
        #expect(following.bounds.lowerBound == 8002)
        #expect(changed[following.bounds.lowerBound].id == "8001")

        changed.removeSubrange(8002 ..< 8010)
        #expect(makeWindow(changed).bounds.lowerBound == 8000)
        let shorter = Array(changed.prefix(8100))
        #expect(makeWindow(shorter).bounds.upperBound == shorter.count)
        viewport.reset()
        #expect(makeWindow(shorter).bounds.lowerBound == 0)
    }

    @Test("collapsing the section containing a deep window preserves its disclosure")
    func collapsedWindowStart() throws {
        let rows = (0 ..< 10000).map { Row(id: String($0)) }
        var groups = stride(from: 0, to: rows.count, by: 1000).map {
            Section(id: $0, rows: Array(rows[$0 ..< $0 + 1000]))
        }
        let window = MessageListWindow(rows: rows, sections: groups, members: \.rows, start: nil)
        let start = try #require(window.start(at: 8300))
        groups[8] = Section(id: 8000, rows: [])
        let collapsed = MessageListWindow(rows: rows, sections: groups, members: \.rows, start: start)
        #expect(collapsed.groups.first?.id == 8000)
        #expect(collapsed.groups.last?.rows.first?.id == "9000")
        #expect(collapsed.bounds.lowerBound == 8000)
    }

    @Test("10k-row cached inbox consumes an older page through the production projection and navigation path")
    @MainActor
    func deepTailBudget() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let key = Self.key(collapsedDateSectionIDs: [], calendarDay: Self.calendar.startOfDay(for: now))
        let initial = (0 ..< 10000).map { Self.header(id: "m-\($0)", date: now.addingTimeInterval(-Double($0))) }
        let page = (10000 ..< 10200).map { Self.header(id: "m-\($0)", date: now.addingTimeInterval(-Double($0))) }
        let cache = MessageListPresentationSnapshotCache()
        _ = cache.snapshot(for: key, headers: initial) { Self.snapshot(headers: initial, collapsedDateSectionIDs: []) }
        let navigation = MailNavigationState(
            selectedFolderID: "inbox",
            selectedMessageID: "m-9000",
            currentFolderHeaders: initial
        )
        #expect(navigation.selectedHeader?.id == "m-9000")
        let clock = ContinuousClock()
        let start = clock.now
        let contains = navigation.pageMembership(for: initial)
        let new = page.filter { !contains($0.id) }
        let combined = initial + new
        try #require(cache.appendTailInPlace(previousHeaders: initial, appended: new, newHeaders: combined,
                                             calendar: Self.calendar, now: now))
        let projection = cache.snapshot(for: key, headers: combined) { Self.snapshot(headers: [], collapsedDateSectionIDs: []) }
        navigation.adoptAppendedHeaders(projection.navigationHeaders, after: initial)
        let elapsed = clock.now - start
        #expect(projection.headers.sharesRetainedBuffer(with: combined))
        #expect(navigation.currentFolderHeaders.sharesRetainedBuffer(with: combined))
        #expect(navigation.selectedHeader?.id == "m-9000")
        #expect(navigation.currentFolderHeaders.last?.id == "m-10199")
        #expect(elapsed < .milliseconds(250))
    }

    @Test("ordered pages share one source buffer and preserve thread offsets after replies and metadata edits")
    func sharedTailBuffer() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let key = Self.key(collapsedDateSectionIDs: [], calendarDay: Self.calendar.startOfDay(for: now))
        let first = [Self.header(id: "a", date: now)]
        let second = [Self.header(id: "b", date: now)]
        let combined = first + second
        let cache = MessageListPresentationSnapshotCache()
        _ = cache.snapshot(for: key, headers: first) { Self.snapshot(headers: first, collapsedDateSectionIDs: []) }
        try #require(cache.appendTailInPlace(previousHeaders: first, appended: second, newHeaders: combined,
                                             calendar: Self.calendar, now: now))
        let joined = cache.snapshot(for: key, headers: combined) { Self.snapshot(headers: [], collapsedDateSectionIDs: []) }
        #expect(joined.headers.sharesRetainedBuffer(with: combined))
        #expect(joined.filteredUngroupedHeaders.sharesRetainedBuffer(with: combined))
        #expect(joined.navigationHeaders.sharesRetainedBuffer(with: combined))
        let replies = [Self.header(id: "c", threadID: "a", date: now.addingTimeInterval(-60)),
                       Self.header(id: "d", threadID: "a", date: now.addingTimeInterval(-120))]
        let extended = combined + replies
        try #require(cache.appendTailInPlace(previousHeaders: combined, appended: replies, newHeaders: extended,
                                             calendar: Self.calendar, now: now))
        let grouped = cache.snapshot(for: key, headers: extended) { Self.snapshot(headers: [], collapsedDateSectionIDs: []) }
        #expect(grouped.headersByThreadID.count(for: "a") == 3)
        #expect(grouped.headersByThreadID["a"]?.map(\.id) == ["d", "c", "a"])
        #expect(joined.headersByThreadID["a"] == first)
        var changed = replies[0]
        changed.snippet = "New preview"
        let patched = grouped.updatingMetadataInPlace(updatedByID: ["c": changed], unreadDelta: 0)
        #expect(patched.headersByThreadID["a"]?[1] == changed)
        #expect(grouped.headersByThreadID["a"]?[1] == replies[0])
        // A collapsed child is absent from the visible index. The thread's
        // source offsets still have to catch duplicates and newer replies.
        for invalid in [replies[1], Self.header(id: "e", threadID: "a", date: now.addingTimeInterval(60))] {
            let accepted = cache.appendTailInPlace(
                previousHeaders: extended, appended: [invalid], newHeaders: extended + [invalid],
                calendar: Self.calendar, now: now
            )
            #expect(!accepted)
        }
    }

    @Test("preview patches keep the shared tail buffer and reject later metadata from a stale source")
    func sharedPreviewBuffer() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let key = Self.key(collapsedDateSectionIDs: [], calendarDay: Self.calendar.startOfDay(for: now))
        let initial = [Self.header(id: "a", date: now), Self.header(id: "b", date: now)]
        let cache = MessageListPresentationSnapshotCache()
        _ = cache.snapshot(for: key, headers: initial) { Self.snapshot(headers: initial, collapsedDateSectionIDs: []) }
        var preview = initial
        preview[0].snippet = "Changed"
        let patched = cache.snapshot(for: key, headers: preview) { Self.snapshot(headers: [], collapsedDateSectionIDs: []) }
        #expect(patched.headers.sharesRetainedBuffer(with: preview))
        #expect(patched.navigationHeaders.sharesRetainedBuffer(with: preview))
        var stale = initial
        stale[1].isRead.toggle()
        cache.patchMetadataInPlace(ids: ["b"], previousHeaders: initial, newHeaders: stale)
        let rebuilt = cache.snapshot(for: key, headers: stale) { Self.snapshot(headers: stale, collapsedDateSectionIDs: []) }
        #expect(rebuilt.dateSections.first?.visibleHeaders.first?.snippet == initial.first?.snippet)
    }

    #if os(macOS)
    @Test("folder keyboard traversal reuses one order across 10k rows and invalidates on visibility changes")
    @MainActor
    func cachedKeyboardOrder() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var key = Self.key(collapsedDateSectionIDs: [], calendarDay: Self.calendar.startOfDay(for: now))
        let initial = (0 ..< 10000).map { Self.header(id: "m-\($0)", date: now.addingTimeInterval(-Double($0))) }
        let cache = MessageListPresentationSnapshotCache()
        let snapshot = cache.snapshot(for: key, headers: initial) { Self.snapshot(headers: initial, collapsedDateSectionIDs: []) }
        let order = snapshot.keyboardModel(threaded: true, expandedThreadIDs: [])
        let repeated = snapshot.keyboardModel(threaded: true, expandedThreadIDs: [])
        #expect(order.rows.sharesRetainedBuffer(with: repeated.rows))
        #expect(repeated.adjacent(to: "m-9998", forward: true) == "m-9999")

        var read = initial
        read[0].isRead.toggle()
        cache.patchMetadataInPlace(ids: ["m-0"], previousHeaders: initial, newHeaders: read)
        let patched = cache.snapshot(for: key, headers: read) { Self.snapshot(headers: [], collapsedDateSectionIDs: []) }
        let afterRead = patched.keyboardModel(threaded: true, expandedThreadIDs: [])
        #expect(afterRead.rows.sharesRetainedBuffer(with: order.rows))

        let reply = Self.header(id: "reply", threadID: "m-0", date: now.addingTimeInterval(-10001))
        let combined = read + [reply]
        try #require(cache.appendTailInPlace(previousHeaders: read, appended: [reply], newHeaders: combined,
                                             calendar: Self.calendar, now: now))
        let joined = cache.snapshot(for: key, headers: combined) { Self.snapshot(headers: [], collapsedDateSectionIDs: []) }
        let collapsed = joined.keyboardModel(threaded: true, expandedThreadIDs: [])
        #expect(collapsed.rightArrowAction(from: "m-0") == .expand(threadKey: "m-0"))
        let expanded = joined.keyboardModel(threaded: true, expandedThreadIDs: ["m-0"])
        #expect(expanded.adjacent(to: "m-0", forward: true) == "reply")
        key.collapsedDateSectionIDs = Set(joined.dateSections.map(\.id))
        let hidden = cache.snapshot(for: key, headers: combined) { Self.snapshot(headers: combined, collapsedDateSectionIDs: []) }
        #expect(hidden.keyboardModel(threaded: true, expandedThreadIDs: ["m-0"]).rows.isEmpty)
        #expect(joined.keyboardModel(threaded: true, expandedThreadIDs: ["m-0"]).rows.count == 10001)
    }
    #endif

    @Test("a fully visible 10k-row projection reads each ID once and still represents appended replies")
    func sharedSelectionProjection() {
        let ids = (0 ..< 10000).map(String.init)
        var reads = 0
        var projection = MessageListSelectionProjection(
            sourceRows: ids, visibleRows: ids, id: { reads += 1; return $0 }, threadKey: { $0 }
        )
        #expect(reads == ids.count)
        projection.appendTail(sourceRows: ["reply"], visibleRows: [], id: { $0 }, threadKey: { _ in "42" })
        #expect(projection.visibleID(for: "reply", expandedThreadIDs: []) == "42")
        #expect(projection.visibleID(for: "reply", expandedThreadIDs: ["42"]) == "reply")
    }

    @Test("row representation does not change the reader target or expansion state")
    @MainActor
    func selectionTargetIsUnchanged() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let parent = Self.header(id: "parent", threadID: "thread", date: now)
        let child = Self.header(id: "child", threadID: "thread", date: now)
        let source = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let navigation = MailNavigationState()
        navigation.selectMessage(child, in: source, headers: [parent, child], expandsSelectedMessage: false)
        let snapshot = MessageListPresentationSnapshot(
            headers: [parent], pinnedMessageIDs: [], groupByDate: false, collapsedDateSectionIDs: [],
            sourceHeaders: [parent, child], sourceID: source, groupsThreads: true
        )
        for expanded: Set<String> in [[], ["thread"]] {
            let row = snapshot.selectedRowID(selectedMessageID: navigation.selectedMessageID,
                                             selectedSourceID: navigation.selectedSourceID,
                                             expandedThreadIDs: expanded)
            #expect(row == (expanded.isEmpty ? parent.id : child.id))
            // The visible parent only paints the selection; a shortcut still acts on the child.
            #expect(snapshot.shortcutTarget(messageID: child.id, source: source)?.id == child.id)
            #expect(snapshot.shortcutTarget(messageID: child.id, source: nil) == nil)
            #expect(navigation.selectedHeader?.id == child.id)
            #expect(navigation.selectedMessageID == child.id)
            #expect(navigation.selectedSourceID == source)
            #expect(navigation.readerExpansionSelectionID == nil)
        }
    }

    @Test("selection and expansion reuse the precomputed map without inspecting source rows")
    func indexedSelectionCost() {
        var inspected = 0
        let ids = (0 ..< 10000).map(String.init)
        let projection = MessageListSelectionProjection(
            sourceRows: ids, visibleRows: [ids[0]], id: { $0 },
            threadKey: { _ in inspected += 1; return "thread" }
        )
        let builtCount = inspected
        for id in ids {
            #expect(projection.visibleID(for: id, expandedThreadIDs: []) == ids[0])
            #expect(projection.visibleID(for: id, expandedThreadIDs: ["thread"]) == id)
        }
        #expect(inspected == builtCount)
    }

    @Test("collapsed selection represents hidden replies; expanded selection stays exact", arguments: [true, false])
    func visibleSelection(groupsThreads: Bool) {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let parent = Self.header(id: "parent", threadID: "thread", date: now)
        let child = Self.header(id: "child", threadID: "thread", date: now.addingTimeInterval(-60))
        let other = Self.header(id: "other", date: now)
        let source = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let snapshot = MessageListPresentationSnapshot(
            headers: [other, parent], pinnedMessageIDs: [], groupByDate: false, collapsedDateSectionIDs: [],
            sourceHeaders: [parent, child, other], sourceID: source, groupsThreads: groupsThreads
        )
        func row(_ id: String?, expanded: Set<String> = []) -> String? {
            snapshot.selectedRowID(selectedMessageID: id, selectedSourceID: source, expandedThreadIDs: expanded)
        }
        #expect(row(child.id) == (groupsThreads ? parent.id : nil))
        #expect(row(child.id, expanded: ["thread"]) == (groupsThreads ? child.id : nil))
        #expect(row(parent.id) == parent.id)
        #expect(row(parent.id, expanded: ["thread"]) == parent.id)
        #expect(row(other.id) == other.id)
        #expect(row(nil) == nil)
        #expect(row("missing") == nil)
        #expect(snapshot.selectedRowID(selectedMessageID: child.id,
                                       selectedSourceID: MailSourceID(accountID: "other", mailboxID: "mailbox"),
                                       expandedThreadIDs: []) == nil)
        #expect(snapshot.selectedRowID(selectedMessageID: parent.id, selectedSourceID: nil,
                                       expandedThreadIDs: []) == nil)
    }

    @Test("wake ordering is shared by visible and navigable message projections")
    func wakeOrderingMatchesNavigableHeaders() {
        let older = Self.header(id: "a", threadID: "thread", date: Date(timeIntervalSince1970: 100))
        let newer = Self.header(id: "z", threadID: "thread", date: Date(timeIntervalSince1970: 200))
        let wakeAt = Date(timeIntervalSince1970: 300)
        let visible = MessageListSortPolicy.sorted(
            [older, newer],
            by: .newestFirst,
            pinnedIDs: [],
            dateOverrides: [older.id: wakeAt, newer.id: wakeAt]
        )
        let navigable = MessageListNavigationHeaders.headers(
            from: visible,
            threadContext: [older, newer]
        )

        #expect(visible.map(\.id) == ["z", "a"])
        #expect(navigable.map(\.id) == ["z", "a"])
    }

    @Test("collapsed row sorting and date sections use the newest visible member date")
    func collapsedRowsUseNewestVisibleMemberDate() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        let today = calendar.startOfDay(for: referenceDate)
        let representative = Self.header(
            id: "representative",
            threadID: "provider-thread",
            date: today.addingTimeInterval(-1800)
        )
        let wakeMember = Self.header(
            id: "wake-member",
            threadID: "provider-thread",
            date: today.addingTimeInterval(-86400)
        )
        let ordinary = Self.header(
            id: "ordinary",
            threadID: "ordinary-thread",
            date: today.addingTimeInterval(-1200)
        )
        let singleton = Self.header(
            id: "singleton",
            threadID: "singleton-thread",
            date: today.addingTimeInterval(-172_800)
        )
        let wakeAt = today.addingTimeInterval(300)
        let singletonWakeAt = today.addingTimeInterval(600)
        let individualDates = [wakeMember.id: wakeAt, singleton.id: singletonWakeAt]
        let sourceRows = [representative, wakeMember, ordinary, singleton]
        let listed = MessageListVisibleHeaders.sortedRows(
            from: sourceRows,
            by: .newestFirst,
            groupByThread: true,
            pinnedIDs: [],
            effectiveDateOverrides: individualDates
        )
        let snapshot = MessageListPresentationSnapshot(
            headers: listed.headers,
            pinnedMessageIDs: [],
            groupByDate: true,
            collapsedDateSectionIDs: [],
            referenceDate: referenceDate,
            calendar: calendar,
            sourceHeaders: sourceRows,
            groupsThreads: true,
            dateOverrides: listed.dateOverrides
        )
        let todayTitle = MessageListDateGrouping.sectionTitle(
            for: wakeAt,
            referenceDate: referenceDate,
            calendar: calendar
        )

        #expect(listed.headers.map(\.id) == [singleton.id, representative.id, ordinary.id])
        #expect(listed.dateOverrides[representative.id] == wakeAt)
        #expect(listed.dateOverrides[singleton.id] == singletonWakeAt)
        #expect(snapshot.dateSections.first(where: { $0.title == todayTitle })?.visibleHeaders.map(\.id) == [
            singleton.id,
            representative.id,
        ])
        #expect(snapshot.headersByThreadID[representative.threadID]?.map(\.id) == [
            wakeMember.id,
            representative.id,
        ])
        #expect(individualDates[representative.id] == nil)
        #expect(individualDates[wakeMember.id] == wakeAt)
    }

    @Test("selection follows filtered representative, date visibility and current header membership")
    func filteredSelectionRepresentative() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let newest = Self.header(id: "newest", threadID: "thread", date: now)
        let match = Self.header(id: "match", threadID: "thread", date: now.addingTimeInterval(-60))
        let other = Self.header(id: "other", date: now)
        func snapshot(_ visible: [MessageHeader], source: [MessageHeader], collapsed: Set<String> = [])
            -> MessageListPresentationSnapshot {
            MessageListPresentationSnapshot(
                headers: visible, pinnedMessageIDs: [match.id], groupByDate: true,
                collapsedDateSectionIDs: collapsed, referenceDate: now,
                sourceHeaders: source, groupsThreads: true
            )
        }
        func row(_ snapshot: MessageListPresentationSnapshot, _ id: String) -> String? {
            snapshot.selectedRowID(selectedMessageID: id, selectedSourceID: nil, expandedThreadIDs: [])
        }
        #expect(row(snapshot([other, match], source: [newest, match, other]), newest.id) == match.id)
        #expect(row(snapshot([newest, other], source: [match, newest, other]), match.id) == newest.id)
        #expect(row(snapshot([match], source: [newest, match, other]), other.id) == nil)
        #expect(row(snapshot([match], source: [newest, match], collapsed: ["Pinned"]), newest.id) == nil)
        #expect(row(snapshot([match], source: [match]), newest.id) == nil)
        #expect(row(snapshot([newest, match], source: [newest, match]), match.id) == match.id)
    }

    @Test("snapshot derives indexes and collapsed date sections once")
    func derivesIndexesAndDateSections() throws {
        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        let first = Self.header(id: "first", date: referenceDate)
        let second = Self.header(id: "second", date: referenceDate.addingTimeInterval(-60))

        let snapshot = MessageListPresentationSnapshot(
            headers: [first, second],
            pinnedMessageIDs: [first.id],
            groupByDate: true,
            collapsedDateSectionIDs: ["Pinned"],
            referenceDate: referenceDate
        )

        #expect(snapshot.visibleIndex(for: first.id) == 0)
        #expect(snapshot.visibleIndex(for: second.id) == 1)
        let pinned = try #require(snapshot.dateSections.first)
        #expect(pinned.title == "Pinned")
        #expect(pinned.visibleHeaders.isEmpty)
    }

    @Test("cache reuses a projection until a presentation input changes")
    func cacheReusesProjection() {
        let headers = [Self.header(id: "first", date: Date(timeIntervalSince1970: 1_800_000_000))]
        let cache = MessageListPresentationSnapshotCache()
        var buildCount = 0
        let key = Self.key(collapsedDateSectionIDs: [])

        _ = cache.snapshot(for: key, headers: headers) {
            buildCount += 1
            return Self.snapshot(headers: headers, collapsedDateSectionIDs: [])
        }
        _ = cache.snapshot(for: key, headers: headers) {
            buildCount += 1
            return Self.snapshot(headers: headers, collapsedDateSectionIDs: [])
        }
        #expect(buildCount == 1)

        // A refresh can provide a new buffer with identical values. It needs no regrouping.
        let refreshed = headers.map { $0 }
        _ = cache.snapshot(for: key, headers: refreshed) {
            buildCount += 1
            return Self.snapshot(headers: headers, collapsedDateSectionIDs: [])
        }
        #expect(buildCount == 1)

        let collapsed = cache.snapshot(
            for: Self.key(collapsedDateSectionIDs: ["Today"]),
            headers: refreshed
        ) {
            buildCount += 1
            return Self.snapshot(headers: refreshed, collapsedDateSectionIDs: ["Today"])
        }
        #expect(collapsed.dateSections.first?.visibleHeaders.isEmpty == true)
        let restored = cache.snapshot(for: key, headers: refreshed) {
            buildCount += 1
            return Self.snapshot(headers: refreshed, collapsedDateSectionIDs: [])
        }
        #expect(restored.dateSections.first?.visibleHeaders == headers)
        #expect(buildCount == 1)
    }

    @Test("a snippet that can change a People filter rebuilds the projection")
    func classifiedRefresh() {
        let cache = MessageListPresentationSnapshotCache()
        var key = Self.key(collapsedDateSectionIDs: [])
        key.showsPeopleUpdatesBar = true
        key.activePeopleUpdatesTab = .people
        var headers = [Self.header(id: "first", date: .now)]
        _ = cache.snapshot(for: key, headers: headers) { Self.snapshot(headers: headers, collapsedDateSectionIDs: []) }
        headers[0].snippet = "Automated notification"
        let result = cache.snapshot(for: key, headers: headers) { Self.snapshot(headers: [], collapsedDateSectionIDs: []) }
        #expect(result.headers.isEmpty)
    }

    @Test("unread and pinned tallies are derived over the source headers")
    func derivesFolderStatsCountsOverSourceHeaders() {
        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        var unread = Self.header(id: "unread", date: referenceDate)
        unread.isRead = false
        var read = Self.header(id: "read", date: referenceDate)
        read.isRead = true
        var hidden = Self.header(id: "hidden", date: referenceDate)
        hidden.isRead = false
        let sourceHeaders = [unread, read, hidden]

        let snapshot = MessageListPresentationSnapshot(
            headers: [unread, read],
            pinnedMessageIDs: [unread.id, hidden.id],
            groupByDate: false,
            collapsedDateSectionIDs: [],
            referenceDate: referenceDate,
            sourceHeaders: sourceHeaders
        )

        #expect(snapshot.unreadHeaderCount == 2)
        #expect(snapshot.pinnedHeaderCount == 2)
    }

    @Test("headers group by thread oldest to newest for expanded rows")
    func groupsHeadersByThreadID() {
        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        let parent = Self.header(id: "parent", threadID: "thread-a", date: referenceDate)
        let oldest = Self.header(
            id: "oldest",
            threadID: "thread-a",
            date: referenceDate.addingTimeInterval(-3600)
        )
        let other = Self.header(id: "other", threadID: "thread-b", date: referenceDate)

        let snapshot = MessageListPresentationSnapshot(
            headers: [parent],
            pinnedMessageIDs: [],
            groupByDate: false,
            collapsedDateSectionIDs: [],
            referenceDate: referenceDate,
            sourceHeaders: [parent, oldest, other]
        )

        // Same result the per-render `ThreadMessageDerivation` filter
        // produced, without re-walking the folder.
        #expect(snapshot.headersByThreadID["thread-a"]?.map(\.id) == ["oldest", "parent"])
        #expect(snapshot.headersByThreadID["thread-b"]?.map(\.id) == ["other"])
    }

    @Test("Date grouping preserves equal-date thread order and selection when no sections are folded")
    func expandedDateSectionSelection() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let first = Self.header(id: "first", threadID: "group", date: date)
        let second = Self.header(id: "second", threadID: "group", date: date)
        let older = Self.header(id: "older", threadID: "group", date: date.addingTimeInterval(-60))
        let single = Self.header(id: "single", date: date.addingTimeInterval(-86400))
        let snapshot = MessageListPresentationSnapshot(
            headers: [first, single], pinnedMessageIDs: [], groupByDate: true, collapsedDateSectionIDs: [],
            referenceDate: date, sourceHeaders: [first, second, older, single], groupsThreads: true
        )
        #expect(snapshot.headersByThreadID["group"] == [older, first, second])
        #expect(snapshot.headersByThreadID["single"] == [single])
        #expect(snapshot.dateSections.flatMap(\.visibleHeaders) == [first, single])
        #expect(snapshot.selectedRowID(selectedMessageID: second.id, selectedSourceID: nil, expandedThreadIDs: []) == first.id)
        #expect(snapshot.selectedRowID(selectedMessageID: single.id, selectedSourceID: nil, expandedThreadIDs: []) == single.id)
    }

    @Test("selection refreshes retained navigation at snooze expiry and clock rollback")
    @MainActor
    func selectionAtSnoozeBoundary() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let headers = [Self.header(id: "active", date: now), Self.header(id: "wake", date: now)]
        let fixture = SelectionProjection(headers: headers)
        let state = LocalMessageWorkflowStatePolicy.snoozing(
            SourceMessageID(sourceID: fixture.sourceID, messageID: "wake"),
            until: now.addingTimeInterval(5), now: now, in: .defaults
        )
        let before = fixture.select(headers[0], now: now, state: state)
        let retained = fixture.select(headers[0], now: now.addingTimeInterval(4), state: state)
        #expect(before.navigationHeaders.map(\.id) == ["active"])
        #expect(retained.navigationHeaders.sharesRetainedBuffer(with: before.navigationHeaders))
        #expect(fixture.buildCount == 1)

        _ = fixture.select(headers[1], now: now.addingTimeInterval(5), state: state)
        #expect(fixture.navigation.currentFolderHeaders.map(\.id) == ["active", "wake"])
        #expect(fixture.navigation.selectedHeader?.id == "wake")
        #expect(fixture.buildCount == 2)

        _ = fixture.select(headers[0], now: now, state: state)
        #expect(fixture.navigation.currentFolderHeaders.map(\.id) == ["active"])
        #expect(fixture.buildCount == 3)
    }

    @Test("selection drops a message exactly at the rolling-week boundary")
    @MainActor
    func selectionAtRollingWeekBoundary() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let headers = [Self.header(id: "current", date: now),
                       Self.header(id: "expires", date: now.addingTimeInterval(-604_795))]
        let fixture = SelectionProjection(headers: headers)
        let filter = MailboxFilterQuery(activeFilters: [.lastWeek])
        _ = fixture.select(headers[1], now: now, filter: filter)
        #expect(fixture.navigation.selectedHeader?.id == "expires")
        _ = fixture.select(headers[0], now: now.addingTimeInterval(5), filter: filter)
        #expect(fixture.navigation.currentFolderHeaders.map(\.id) == ["current"])
        #expect(fixture.navigation.selectedHeader?.id == "current")
        #expect(fixture.buildCount == 2)
    }

    @Test("selection refreshes Today membership and date sections across calendar midnight")
    @MainActor
    func selectionAtCalendarMidnight() {
        let calendar = Self.calendar
        let midnight = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let before = midnight.addingTimeInterval(-1)
        let headers = [Self.header(id: "yesterday", date: before),
                       Self.header(id: "today", date: midnight)]
        let fixture = SelectionProjection(headers: headers)
        let filter = MailboxFilterQuery(activeFilters: [.today])
        let old = fixture.select(headers[0], now: before, filter: filter)
        #expect(old.navigationHeaders.map(\.id) == ["yesterday"])
        let current = fixture.select(headers[1], now: midnight, filter: filter)
        #expect(current.navigationHeaders.map(\.id) == ["today"])
        #expect(current.dateSections.first?.visibleHeaders.map(\.id) == ["today"])
        #expect(fixture.navigation.selectedHeader?.id == "today")
        #expect(fixture.buildCount == 2)
    }

    @Test("selection reads current workflow state and undo without a header reload")
    @MainActor
    func selectionAfterWorkflowChange() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let headers = [Self.header(id: "active", date: now), Self.header(id: "done", date: now)]
        let fixture = SelectionProjection(headers: headers)
        let initial = fixture.select(headers[1], now: now)
        let state = LocalMessageWorkflowStatePolicy.markingDone(
            [SourceMessageID(sourceID: fixture.sourceID, messageID: "done")], now: now, in: .defaults
        )
        _ = fixture.select(headers[0], now: now, state: state)
        #expect(fixture.navigation.currentFolderHeaders.map(\.id) == ["active"])
        #expect(fixture.navigation.selectedHeader?.id == "active")
        _ = fixture.select(headers[1], now: now)
        #expect(fixture.navigation.currentFolderHeaders == initial.navigationHeaders)
        #expect(fixture.navigation.selectedHeader?.id == "done")
        #expect(fixture.buildCount == 3)
    }

    @Test("grouping capability changes invalidate filtered parent and reply navigation", arguments: [false, true])
    @MainActor
    func selectionAfterGroupingCapabilityChange(sourceOwned: Bool) {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var parent = Self.header(id: "parent", threadID: "thread", date: now)
        parent.isFlagged = true
        let reply = Self.header(id: "reply", threadID: "thread", date: now.addingTimeInterval(-1))
        let other = Self.header(id: "other", date: now)
        let fixture = SelectionProjection(headers: [parent, reply, other])
        let filter = MailboxFilterQuery(activeFilters: [.flagged])
        _ = fixture.select(parent, now: now, filter: filter, supportsThreadGrouping: false, sourceOwned: sourceOwned)
        #expect(fixture.navigation.currentFolderHeaders.map(\.id) == ["parent"])
        let grouped = fixture.select(parent, now: now, filter: filter, sourceOwned: sourceOwned)
        #expect(grouped.headers.map(\.id) == ["parent"])
        #expect(grouped.navigationHeaders.map(\.id) == ["parent", "reply"])
        _ = fixture.select(reply, now: now, filter: filter, sourceOwned: sourceOwned)
        #expect(fixture.navigation.selectedHeader?.id == "reply")
        #expect(fixture.navigation.currentFolderHeaders.sharesRetainedBuffer(with: grouped.navigationHeaders))
        #expect(fixture.navigation.readerExpansionSelectionID == "reply")
        #expect(fixture.buildCount == 2)
        _ = fixture.select(parent, now: now, filter: filter, supportsThreadGrouping: false, sourceOwned: sourceOwned)
        #expect(fixture.navigation.currentFolderHeaders.map(\.id) == ["parent"])
        #expect(fixture.navigation.selectedHeader?.id == "parent")
        #expect(fixture.buildCount == 3)
    }

    @MainActor
    private final class SelectionProjection {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let headers: [MessageHeader]
        let navigation = MailNavigationState(selectedFolderID: "inbox")
        let cache = MessageListPresentationSnapshotCache()
        let tracker = MailboxListTemporalInvalidationTracker()
        var buildCount = 0

        init(headers: [MessageHeader]) { self.headers = headers }

        func select(
            _ header: MessageHeader,
            now: Date,
            filter: MailboxFilterQuery = .none,
            state: LocalMessageWorkflowState = .defaults,
            supportsThreadGrouping: Bool = true,
            sourceOwned: Bool = false
        ) -> MessageListPresentationSnapshot {
            let calendar = MessageListPresentationSnapshotTests.calendar
            let key = MessageListPresentationSnapshotTests.key(
                collapsedDateSectionIDs: [], filter: filter, workflowState: state,
                temporalKey: tracker.key(headers: headers, filter: filter, workflowMode: .active,
                                         workflowState: state, now: now),
                calendarDay: calendar.startOfDay(for: now), supportsThreadGrouping: supportsThreadGrouping
            )
            let snapshot = cache.snapshot(for: key, headers: headers) {
                buildCount += 1
                let filtered = MessageListSortPolicy.filtered(headers, by: filter, now: now, calendar: calendar)
                let visible = LocalMessageWorkflowVisibilityPolicy.headers(
                    filtered, sourceID: sourceID, mode: .active, state: state, now: now
                )
                return MessageListPresentationSnapshot(
                    headers: MessageListVisibleHeaders.headers(from: visible, groupByThread: true),
                    pinnedMessageIDs: [], groupByDate: true, collapsedDateSectionIDs: [],
                    referenceDate: now, calendar: calendar, sourceHeaders: headers,
                    navigationHeaders: MessageListNavigationHeaders.headers(
                        from: visible, threadContext: supportsThreadGrouping ? headers : []
                    )
                )
            }
            if sourceOwned {
                navigation.selectMessage(header, in: sourceID, headers: snapshot.navigationHeaders)
            } else {
                navigation.selectMessage(header, from: snapshot.navigationHeaders)
            }
            return snapshot
        }
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    @Test("older mail still joins the list quickly when snoozed or done messages are elsewhere")
    func tailAppendWithUnrelatedWorkflowState() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let source = MailSourceID(accountID: "account", mailboxID: "mailbox")
        let other = MailSourceID(accountID: "other", mailboxID: "mailbox")
        let first = (0 ..< 4).map { Self.header(id: "m-\($0)", threadID: "t-\($0)", date: now.addingTimeInterval(-Double($0))) }
        let page = [Self.header(id: "m-4", threadID: "t-1", date: now.addingTimeInterval(-10)),
                    Self.header(id: "m-5", threadID: "t-5", date: now.addingTimeInterval(-11))]
        let combined = first + page
        func snooze(_ id: String, _ source: MailSourceID) -> LocalMessageSnooze {
            .init(messageID: .init(sourceID: source, messageID: id), wakeAt: now.addingTimeInterval(60), createdAt: now)
        }
        func done(_ id: String, _ source: MailSourceID) -> LocalMessageDone {
            .init(messageID: .init(sourceID: source, messageID: id), completedAt: now)
        }
        func visible(_ headers: [MessageHeader], _ state: LocalMessageWorkflowState) -> [MessageHeader] {
            LocalMessageWorkflowVisibilityPolicy.headers(headers, sourceID: source, mode: .active, state: state, now: now)
        }
        func build(_ headers: [MessageHeader], _ state: LocalMessageWorkflowState) -> MessageListPresentationSnapshot {
            let shown = visible(headers, state)
            var threads = Set<String>()
            return MessageListPresentationSnapshot(
                headers: shown.filter { threads.insert($0.threadID).inserted }, pinnedMessageIDs: [], groupByDate: true,
                collapsedDateSectionIDs: [], referenceDate: now, calendar: Self.calendar, sourceHeaders: headers,
                filteredUngroupedHeaders: shown, navigationHeaders: shown, sourceID: source, groupsThreads: true
            )
        }
        // (state, whether the quick path may be used)
        let cases: [(LocalMessageWorkflowState, Bool)] = [
            (.init(snoozes: [snooze("m-1", other)], doneMessages: [done("m-5", other)]), true),
            (.init(snoozes: [snooze("gone", source)], doneMessages: [done("gone", source)]), true),
            (.init(doneMessages: [done("m-3", source)]), true),
            (.init(doneMessages: [done("m-1", source)]), false),
            (.init(doneMessages: [done("m-5", source)]), false),
            (.init(snoozes: [snooze("m-3", source)]), false),
            (.init(snoozes: [snooze("m-5", source)]), false),
        ]
        for (state, quick) in cases {
            let key = Self.key(collapsedDateSectionIDs: [], workflowState: state, calendarDay: Self.calendar.startOfDay(for: now))
            let cache = MessageListPresentationSnapshotCache()
            _ = cache.snapshot(for: key, headers: first) { build(first, state) }
            let accepted = cache.appendTailInPlace(
                previousHeaders: first, appended: page, newHeaders: combined, calendar: Self.calendar, now: now,
                workflowProjection: {
                    LocalMessageWorkflowConversationProjection(
                        candidates: combined.map { .init(sourceID: source, header: $0) }, state: state, now: now
                    )
                }
            )
            #expect(accepted == quick)
            guard accepted else { continue }
            let extended = cache.snapshot(for: key, headers: combined) { build([], state) }
            let rebuilt = build(combined, state)
            #expect(extended.headers == rebuilt.headers)
            #expect(extended.filteredUngroupedHeaders == rebuilt.filteredUngroupedHeaders)
            #expect(extended.navigationHeaders == rebuilt.navigationHeaders)
            #expect(extended.dateSections == rebuilt.dateSections)
            #expect(extended.unreadHeaderCount == rebuilt.unreadHeaderCount)
            for thread in Set(combined.map(\.threadID)) {
                #expect(extended.headersByThreadID[thread] == rebuilt.headersByThreadID[thread])
            }
        }
    }

    private static func key(
        collapsedDateSectionIDs: Set<MessageListDateSection.ID>,
        filter: MailboxFilterQuery = .none,
        workflowState: LocalMessageWorkflowState = .defaults,
        temporalKey: MailboxListTemporalInvalidationKey = .init(expiredSnoozeCount: 0, lastWeekIncludedCount: 0),
        calendarDay: Date = Date(timeIntervalSince1970: 1_800_000_000),
        supportsThreadGrouping: Bool = true
    ) -> MessageListPresentationSnapshotCache.Key {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "mailbox")
        return MessageListPresentationSnapshotCache.Key(
            groupByThread: true,
            pinnedMessageIDs: [],
            mailboxFilter: filter,
            workflowSourceID: sourceID,
            workflowVisibilityMode: .active,
            workflowState: workflowState,
            sourceID: sourceID,
            activeInboxCategory: .all,
            inboxClassificationModeRaw: InboxClassificationMode.off.rawValue,
            inboxCategoryOverrideRevision: 0,
            mailboxSortOrder: .newestFirst,
            groupByDate: true,
            collapsedDateSectionIDs: collapsedDateSectionIDs,
            temporalInvalidationKey: temporalKey,
            calendarDay: calendarDay,
            calendarIdentifier: .gregorian,
            calendarTimeZoneIdentifier: "UTC",
            localeIdentifier: "en_US_POSIX",
            supportsThreadGrouping: supportsThreadGrouping
        )
    }

    private static func snapshot(
        headers: [MessageHeader],
        collapsedDateSectionIDs: Set<MessageListDateSection.ID>
    ) -> MessageListPresentationSnapshot {
        MessageListPresentationSnapshot(
            headers: headers,
            pinnedMessageIDs: [],
            groupByDate: true,
            collapsedDateSectionIDs: collapsedDateSectionIDs,
            referenceDate: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }

    private static func header(
        id: String,
        threadID: String? = nil,
        date: Date
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: threadID ?? id,
            folderID: "inbox",
            from: Correspondent(email: "sender@example.org"),
            subject: id,
            snippet: "Preview",
            date: date
        )
    }
}
