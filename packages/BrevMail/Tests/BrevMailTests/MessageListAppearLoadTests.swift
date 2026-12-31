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
import SwiftUI
import Testing
#if os(macOS)
import AppKit

@Suite("Message list appear load", .serialized)
@MainActor
struct MessageListAppearLoadTests {
    #if DEBUG
    enum InitialVisibility: CaseIterable { case empty, hidden, clipped }

    @Test("The first row reports once after becoming visible", arguments: InitialVisibility.allCases)
    func delayedVisibility(initial: InitialVisibility) async {
        func drainQueue() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        let frame = NSRect(x: 0, y: 0, width: 320, height: 240)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: frame)
        window.contentView = scroll
        let document = NSView(frame: frame)
        scroll.documentView = document
        var reports = 0
        let probe = FirstRowProbe(enabled: true) { reports += 1 }
        let marker = FirstRowMarker(frame: initial == .empty ? .zero : frame)
        marker.probe = probe
        document.isHidden = initial == .hidden
        if initial == .clipped { marker.setFrameOrigin(NSPoint(x: 0, y: frame.height + 10)) }
        document.addSubview(marker)
        await drainQueue()
        #expect(reports == 0)

        switch initial {
        case .empty:
            marker.setFrameSize(frame.size)
        case .hidden:
            document.isHidden = false
            marker.viewWillDraw()
        case .clipped:
            marker.setFrameOrigin(.zero)
            marker.viewWillDraw()
        }
        await drainQueue()
        #expect(reports == 1)
        let second = FirstRowMarker(frame: frame)
        second.probe = probe
        document.addSubview(second)
        marker.viewWillDraw()
        await drainQueue()
        #expect(reports == 1)
    }
    #endif

    @Test(
        "moving a 10k list window in either direction keeps a clipped row within one point",
        .timeLimit(.minutes(1)), arguments: [false, true]
    )
    func windowShiftKeepsOffset(delayMarkers: Bool) async throws {
        let fixture = WindowedList(delayMarkers: delayMarkers)
        let host = NSHostingView(rootView: fixture)
        host.frame = CGRect(x: 0, y: 0, width: 360, height: 600)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        for _ in 0 ..< 200 where findTable(in: host)?.numberOfRows != MessageListViewport.capacity {
            try await Task.sleep(for: .milliseconds(10))
        }
        let table = try #require(findTable(in: host))
        try #require(table.numberOfRows == MessageListViewport.capacity)
        let clip = try #require(table.enclosingScrollView?.contentView)
        let row = MessageListViewport.capacity * 2 / 3
        clip.scroll(to: CGPoint(x: 0, y: table.rect(ofRow: row).minY + 13))
        while table.rowView(atRow: row, makeIfNecessary: false) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        host.layoutSubtreeIfNeeded()
        let offset = table.rect(ofRow: row).minY - clip.bounds.minY
        try #require(offset < 0 && offset > -table.rect(ofRow: row).height)
        for forward in [true, false] {
            let start = fixture.slice.start(movingForward: forward)
            let revision = fixture.viewport.revision
            fixture.viewport.move(to: start)
            try #require(fixture.viewport.revision != revision)
            // Wait for the saved offset to be applied, including after cell reuse.
            while fixture.viewport.hasPendingRestore {
                try await Task.sleep(for: .milliseconds(10))
            }
            host.layoutSubtreeIfNeeded()
            try #require(fixture.viewport.start == start)
            let index = row - fixture.slice.bounds.lowerBound
            #expect(abs(table.rect(ofRow: index).minY - clip.bounds.minY - offset) <= 1)
        }
    }

    @Test("an outgoing marker cannot hide a live row with the same ID", .timeLimit(.minutes(1)))
    func recycledMarkerKeepsOffset() async throws {
        let host = NSHostingView(rootView: List(0 ..< 40, id: \.self) { index in
            Text(verbatim: String(index)).frame(height: index.isMultiple(of: 2) ? 48 : 80)
        }.listStyle(.plain))
        host.frame = CGRect(x: 0, y: 0, width: 360, height: 600)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        let row = 2
        while (findTable(in: host)?.numberOfRows ?? 0) <= row {
            try await Task.sleep(for: .milliseconds(10))
        }
        let table = try #require(findTable(in: host))
        while table.rowView(atRow: row, makeIfNecessary: false) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        host.layoutSubtreeIfNeeded()
        let scroll = try #require(table.enclosingScrollView)
        let rowView = try #require(table.rowView(atRow: row, makeIfNecessary: false))
        let viewport = MessageListViewport()
        let first = NSView(frame: rowView.bounds)
        let second = NSView(frame: rowView.bounds)
        viewport.register(first, id: "message")
        viewport.register(second, id: "message")

        // Swap the same two views without changing the map. Both enumeration
        // orders must find the live row, even with the old view still attached.
        for (live, stale, offset) in [(first, second, CGFloat(-13)), (second, first, CGFloat(-7))] {
            table.addSubview(stale)
            rowView.addSubview(live)
            try #require(stale.window === window && table.row(for: stale) == -1)
            try #require(table.row(for: live) == row)
            live.isHidden = true
            #expect(!viewport.correctOffset(of: "message", to: offset))
            live.isHidden = false
            #expect(viewport.correctOffset(of: "message", to: offset))
            let top = scroll.contentView.bounds.minY + scroll.contentInsets.top
            #expect(abs(table.rect(ofRow: row).minY - top - offset) <= 1)
        }
    }

    @Test("a prepend keeps a partially visible message at the same pixel away from the top", .timeLimit(.minutes(1)))
    func prependKeepsOffset() async throws {
        let ids = (0 ..< 70).map { "m\($0)" }
        let list = HostedList(ids: ids)
        defer { list.close() }
        try await list.waitForHeaders(ids)
        try await list.settle()
        let table = try #require(list.table)
        let clip = try #require(table.enclosingScrollView?.contentView)
        let row = 35
        clip.scroll(to: CGPoint(x: 0, y: table.rect(ofRow: row).minY + 12))
        try await list.settle()
        let original = table.rect(ofRow: row).minY - clip.bounds.minY
        try #require(clip.bounds.minY > 0)
        list.backend.insertNewest("first")
        list.backend.insertNewest("second")
        list.navigation.requestReload()
        try await list.waitForHeaders(["second", "first"] + ids)
        try await list.settle()
        let current = table.rect(ofRow: row + 2).minY - clip.bounds.minY
        #expect(abs(current - original) <= 1)
    }

    @Test("a refresh of a deep exhausted folder rechecks the last cursor", .timeLimit(.minutes(1)))
    func refreshDeepExhaustedFolder() async throws {
        let list = HostedList(pageSize: 1, ids: ["a", "b", "c", "d"])
        defer { list.close() }
        try await list.waitForHeaders(["a", "b", "c", "d"])
        list.backend.appendOlder("e")
        list.navigation.requestReload()
        try await list.waitForHeaders(["a", "b", "c", "d", "e"])
        #expect(list.backend.firstPageFetchCount == 2)
    }

    @Test("a full page of arrivals leaves the selected older message in the reading window", .timeLimit(.minutes(1)))
    func fullPageArrivals() async throws {
        let list = HostedList(pageSize: 2)
        defer { list.close() }
        try await list.waitForHeaders(["a", "b", "c"])
        list.navigation.selectedMessageID = "c"
        list.backend.insertNewest("first")
        list.backend.insertNewest("second")
        // The first page alone must retain the reading window, before
        // automatic pagination gets a chance to rediscover the old messages.
        list.backend.rejectOlderPage = { _ in true }
        list.navigation.requestReload()
        for _ in 0 ..< 500 where list.navigation.currentFolderHeaders.first?.id != "second" {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(list.navigation.currentFolderHeaders.map(\.id) == ["second", "first", "a", "b", "c"])
        #expect(list.navigation.selectedHeader?.id == "c")
    }

    @Test("compact parent and reply rows keep the same height as previews load")
    func compactPreviewGeometry() {
        for size in MailboxTextSize.allCases {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            func heights(_ snippet: String) -> [CGFloat] {
                let header = MessageHeader(id: "a", threadID: "t", folderID: "inbox",
                                           from: Correspondent(name: "Ada Lovelace", email: "ada@example.org"),
                                           subject: "Review", snippet: snippet, date: now)
                func parentHeight(lines: Int, compactWidth: Bool) -> CGFloat {
                    let parent = MessageListRow(
                        header: header, threadCount: 2, isSelected: false, isChecked: false, isInSelectionMode: false,
                        isPinned: false, isThreadExpanded: true, showAvatar: true, previewLineCount: lines,
                        isCompactWidth: compactWidth, fontFamily: .system, textSize: size,
                        density: compactWidth ? .comfortable : .compact, showsAbsoluteArrivalTime: false,
                        sourceContext: nil, isBlockedSender: false, hasFollowUp: false, referenceDate: now,
                        onActivate: {}, onToggleCheck: {}, onToggleThread: {}
                    )
                    return NSHostingView(rootView: parent.frame(width: compactWidth ? 320 : 300)).fittingSize.height
                }
                let oneLine = parentHeight(lines: 1, compactWidth: true)
                let twoLines = parentHeight(lines: 2, compactWidth: true)
                let threeLines = parentHeight(lines: 3, compactWidth: true)
                #expect(twoLines > oneLine)
                #expect(threeLines > twoLines)
                let child = ThreadInlineChildRow(header: header, isSelected: false, onSelect: {},
                                                 textSize: size, density: .compact, referenceDate: now)
                return [oneLine, twoLines, threeLines, parentHeight(lines: 2, compactWidth: false),
                        NSHostingView(rootView: child.frame(width: 300)).fittingSize.height]
            }
            let empty = heights("")
            #expect(empty.allSatisfy { $0 > 0 })
            #expect(heights("Short preview") == empty)
            #expect(heights(String(repeating: "Long preview ", count: 10)) == empty)
        }
    }

    @Test("successive saves update the selected draft without changing its ID", .timeLimit(.minutes(1)))
    func sameDraftRefresh() async throws {
        let list = HostedList(folder: Folder(id: "drafts", name: "Drafts", role: .drafts))
        defer { list.close() }
        try await list.waitForHeaders(["a", "b", "c"])
        list.navigation.selectedMessageID = "a"
        for text in ["First version", "Second version"] {
            list.backend.editFirstSnippet(text)
            list.navigation.requestReload()
            await Task.yield()
            list.navigation.requestReload()
            for _ in 0 ..< 500 where list.navigation.selectedHeader?.snippet != text {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(list.navigation.selectedHeader?.id == "a")
            #expect(list.navigation.selectedHeader?.snippet == text)
            #expect(list.navigation.currentFolderHeaders.first?.snippet == text)
        }
    }

    @Test("A failed same-folder refresh preserves loaded mail, reader and retry", .timeLimit(.minutes(1)))
    func failedRefreshKeepsReader() async throws {
        let list = HostedList(pageSize: 2)
        defer { list.close() }
        try await list.waitForHeaders(["a", "b", "c"])
        list.navigation.selectedMessageID = "b"
        list.backend.rejectFirstPage = true
        list.navigation.requestReload()
        // Keep rejection enabled until the refresh actually reaches the backend.
        // The main actor can be busy with other hosted views in the package suite.
        while list.backend.firstPageFetchCount < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await list.settle()
        #expect(list.backend.firstPageFetchCount == 2)
        #expect(list.navigation.currentFolderHeaders.map(\.id) == ["a", "b", "c"])
        #expect(list.navigation.selectedHeader?.id == "b")
        list.backend.rejectFirstPage = false
        list.backend.insertNewest("new")
        list.navigation.requestReload()
        try await list.waitForHeaders(["new", "a", "b", "c"])
        #expect(list.backend.firstPageFetchCount == 3)
        #expect(list.navigation.selectedHeader?.id == "b")
    }

    @Test("a paged folder refresh keeps displaced rows and removes a deleted first-page row", .timeLimit(.minutes(1)))
    func pagedRefreshKeepsLoadedRows() async throws {
        let list = HostedList(pageSize: 2)
        defer { list.close() }
        try await list.waitForHeaders(["a", "b", "c"])
        list.backend.insertNewest("new")
        list.navigation.requestReload()
        try await list.waitForHeaders(["new", "a", "b", "c"])
        list.backend.remove("a")
        list.navigation.requestReload()
        try await list.waitForHeaders(["new", "b", "c"])
        #expect(list.backend.firstPageFetchCount == 3)
    }

    @Test("successive arrivals preserve displaced rows after an exhausted-folder recheck fails", .timeLimit(.minutes(1)))
    func interruptedExhaustedRefresh() async throws {
        let list = HostedList(pageSize: 2)
        defer { list.close() }
        try await list.waitForHeaders(["a", "b", "c"])
        // Allow the boundary read inside a refresh. Fail scroll-triggered reads after the
        // first page is published so they cannot repair a row the refresh itself dropped.
        let navigation = list.navigation
        list.backend.rejectOlderPage = { newest in navigation.currentFolderHeaders.first?.id == newest }
        navigation.requestReload()
        while list.backend.rejectedPageCount == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }

        list.backend.insertNewest("first")
        list.navigation.requestReload()
        try await list.waitForHeaders(["first", "a", "b", "c"])
        list.backend.insertNewest("second")
        list.navigation.requestReload()
        while navigation.currentFolderHeaders.first?.id != "second" {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(navigation.currentFolderHeaders.map(\.id) == ["second", "first", "a", "b", "c"])
    }

    @Test("refresh finds older mail moved into a fully loaded folder", .timeLimit(.minutes(1)))
    func refreshExhaustedFolder() async throws {
        let list = HostedList(pageSize: 2)
        defer { list.close() }
        try await list.waitForHeaders(["a", "b", "c"])
        list.backend.appendOlder("d")
        list.navigation.requestReload()
        try await list.waitForHeaders(["a", "b", "c", "d"])
        #expect(list.backend.firstPageFetchCount == 2)
    }

    @Test("an appearance with empty search text fetches the first page once", .timeLimit(.minutes(1)))
    func appearFetchesFirstPageOnce() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.waitForHeaders(["a", "b", "c"])
        try await list.settle()
        #expect(list.backend.firstPageFetchCount == 1)
    }

    @Test("clearing the search text reloads the folder once", .timeLimit(.minutes(1)))
    func clearingSearchReloadsFolderOnce() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.waitForHeaders(["a", "b", "c"])
        list.navigation.searchText = "b"
        try await list.waitForHeaders(["b"])
        #expect(list.backend.searchCount == 1)
        list.navigation.searchText = ""
        try await list.waitForHeaders(["a", "b", "c"])
        try await list.settle()
        #expect(list.backend.firstPageFetchCount == 2)
    }

    @Test("a search option change with empty search text does not refetch the folder", .timeLimit(.minutes(1)))
    func searchOptionChangeWithoutTextKeepsFolderPage() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.waitForHeaders(["a", "b", "c"])
        try await list.settle()
        // What `reconcileSearchExecutionWithBackendCapabilities()` does on a folder
        // switch to a backend without the selected search mode.
        list.navigation.searchExecution = .serverOnly
        try await list.settle()
        #expect(list.backend.firstPageFetchCount == 1)
    }

    @Test("a search option change with search text runs the search again", .timeLimit(.minutes(1)))
    func searchOptionChangeWithTextSearchesAgain() async throws {
        let list = HostedList(searchText: "b")
        defer { list.close() }
        try await list.waitForHeaders(["b"])
        try await list.settle()
        list.navigation.searchExecution = .serverOnly
        // The re-run goes through the search debounce, so wait for it rather
        // than for a fixed interval; a slow CI runner outlasts `settle()`.
        try await list.waitForSearchCount(2)
        #expect(list.backend.searchCount == 2)
        #expect(list.backend.firstPageFetchCount == 0)
    }

    @Test("an appearance with search text searches once and skips the folder page", .timeLimit(.minutes(1)))
    func appearWithSearchTextSearchesOnce() async throws {
        let list = HostedList(searchText: "b")
        defer { list.close() }
        try await list.waitForHeaders(["b"])
        try await list.settle()
        #expect(list.backend.searchCount == 1)
        #expect(list.backend.firstPageFetchCount == 0)
    }
}

/// Drive a window shift at a known scroll offset, independently of List's prefetch distance.
@MainActor
private struct WindowedList: View {
    struct Row: Identifiable { let id: String }
    let delayMarkers: Bool
    @State private var recreated = false
    let viewport = MessageListViewport()
    let rows = (0 ..< 10000).map { Row(id: String($0)) }

    var slice: MessageListWindow<Row, Row> {
        MessageListWindow(rows: rows, sections: [], members: { _ in [] }, start: viewport.start)
    }

    var body: some View {
        let window = slice
        let revision = viewport.revision
        let showMarkers = !delayMarkers || !window.hasNewer || recreated
        ScrollViewReader { proxy in
            List(window.rows) { row in
                Text(verbatim: row.id)
                    .frame(height: 48)
                    .background {
                        if showMarkers {
                            MessageListRowTracking(
                                hoverState: MessageListRowHoverState(),
                                marker: MessageListViewportMarker(id: row.id, viewport: viewport)
                            )
                        }
                    }
            }
            .listStyle(.plain)
            .onChange(of: revision) {
                #expect(window.bounds.lowerBound == (viewport.start?.offset ?? 0))
                viewport.restore(proxy: proxy, in: window)
                // Simulate List recycling the cell until after scrollTo has aligned the row at the top.
                if delayMarkers, window.hasNewer {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) { recreated = true }
                }
            }
        }
    }
}

@MainActor
private func findTable(in view: NSView) -> NSTableView? {
    if let table = view as? NSTableView { return table }
    return view.subviews.lazy.compactMap { findTable(in: $0) }.first
}

/// A `MessageListView` in a window, so its `.task` and `.onChange` modifiers run.
@MainActor
private struct HostedList {
    let backend: FirstPageCountingBackend
    let navigation = MailNavigationState()
    private let window: NSWindow

    var table: NSTableView? { window.contentView.flatMap { findTable(in: $0) } }

    init(searchText: String = "", pageSize: Int? = nil, ids: [String] = ["a", "b", "c"],
         folder: Folder = Folder(id: "inbox", name: "Inbox", role: .inbox)) {
        let headers = ids.enumerated().map { index, id in
            MessageHeader(id: id, threadID: id, folderID: folder.id,
                          from: Correspondent(email: "fixture@example.org"),
                          subject: id, snippet: "", date: Date(timeIntervalSince1970: Double(300 - index)),
                          isRead: false)
        }
        backend = FirstPageCountingBackend(folder: folder, headers: headers, pageSize: pageSize)
        let source = MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
        navigation.selectedFolderID = folder.id
        navigation.selectedSourceID = source
        navigation.searchText = searchText
        let host = NSHostingView(rootView: MessageListView(
            navigation: navigation, backend: backend, sourceID: source,
            folder: folder, allFolders: [folder],
            localMessageWorkflowState: .constant(.defaults),
            composeActions: MailComposePresentationActions(
                newMessage: {}, reply: { _ in }, replyAll: { _ in }, forward: { _ in }
            )
        ))
        host.frame = CGRect(x: 0, y: 0, width: 600, height: 600)
        window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
    }

    func close() { window.close() }

    func waitForHeaders(_ ids: [String]) async throws {
        while navigation.currentFolderHeaders.map(\.id) != ids {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Waits for the backend to have run `count` searches, for at most ten seconds.
    func waitForSearchCount(_ count: Int) async throws {
        for _ in 0 ..< 1000 where backend.searchCount < count {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Leaves room for a redundant load to start; nothing signals that one did not.
    func settle() async throws {
        try await Task.sleep(for: .milliseconds(300))
    }
}
#endif

/// Counts page fetches. By default it answers on the main actor without suspending, like a
/// backend serving the page from a warm cache, so a load has always finished before the
/// next main-actor job runs and a redundant one cannot hide behind the in-flight check.
/// `MessageListPagingIOSTests` pages through it too.
final class FirstPageCountingBackend: MailBackend, @unchecked Sendable {
    let account = BrevAccount(id: "counting", displayName: "Counting", emailAddress: "counting@example.org")
    let capabilities: BackendCapabilities = []
    private let folder: Folder
    @MainActor private var headers: [MessageHeader]
    private let pageSize: Int?
    @MainActor var rejectFirstPage = false
    @MainActor var firstPageError: any Error = URLError(.networkConnectionLost)
    @MainActor var rejectOlderPage: (String?) -> Bool = { _ in false }
    @MainActor var olderPageGate: AsyncStream<Void>?
    @MainActor private(set) var olderPageFetchCount = 0
    @MainActor private(set) var rejectedPageCount = 0
    @MainActor private(set) var firstPageFetchCount = 0
    @MainActor private(set) var searchCount = 0

    @MainActor init(folder: Folder, headers: [MessageHeader], pageSize: Int?) {
        self.pageSize = pageSize
        self.folder = folder
        self.headers = headers
    }

    @MainActor func editFirstSnippet(_ text: String) {
        headers[0].snippet = text
    }

    @MainActor func insertNewest(_ id: String) {
        headers.insert(MessageHeader(
            id: id,
            threadID: id,
            folderID: folder.id,
            from: Correspondent(email: "fixture@example.org"),
            subject: id,
            snippet: "",
            date: Date(timeIntervalSince1970: (headers.first?.date.timeIntervalSince1970 ?? 0) + 1)
        ), at: 0)
    }

    @MainActor func appendOlder(_ id: String) {
        headers.append(MessageHeader(id: id, threadID: id, folderID: folder.id, from: Correspondent(email: "fixture@example.org"),
                                     subject: id, snippet: "", date: Date(timeIntervalSince1970: 100)))
    }

    @MainActor func remove(_ id: String) { headers.removeAll { $0.id == id } }

    @MainActor
    func messages(in _: Folder, pageToken: String?) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) {
        if pageToken == nil {
            firstPageFetchCount += 1
            if rejectFirstPage { throw firstPageError }
        } else {
            olderPageFetchCount += 1
            if let olderPageGate { for await _ in olderPageGate {} }
            if rejectOlderPage(headers.first?.id) {
                rejectedPageCount += 1
                throw URLError(.networkConnectionLost)
            }
        }
        guard let pageSize else { return (headers, nil) }
        let start = pageToken.flatMap(Int.init) ?? 0
        let page = Array(headers.dropFirst(start).prefix(pageSize))
        return (page, start + pageSize < headers.count ? String(start + pageSize) : nil)
    }

    @MainActor
    func messages(in folder: Folder, sourceID _: MailSourceID, pageToken: String?) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) {
        try await messages(in: folder, pageToken: pageToken)
    }

    @MainActor
    func search(_ query: SearchQuery) async throws -> [MessageHeader] {
        searchCount += 1
        return headers.filter { $0.subject == query.text }
    }

    @MainActor
    func search(_ query: SearchQuery, sourceID _: MailSourceID) async throws -> [MessageHeader] {
        try await search(query)
    }

    func connect() async throws {}
    func disconnect() async {}
    func folders() async throws -> [Folder] { [folder] }
    func refresh(folder _: Folder) async throws {}

    func currentMailbox() async throws -> Mailbox {
        Mailbox(id: account.id, email: account.emailAddress, displayName: account.displayName, isPrimary: true)
    }

    func switchMailbox(id _: String) async throws {}

    func body(for messageID: String) async throws -> MessageBody {
        MessageBody(messageID: messageID)
    }

    func setRead(_: Bool, for _: [String]) async throws {}
    func setFlagged(_: Bool, for _: [String]) async throws {}
    func move(messageIDs _: [String], to _: Folder) async throws {}
    func delete(messageIDs _: [String]) async throws {}
    func save(draft: Draft) async throws -> Draft { draft }
    func discard(draftID _: String) async throws {}
    func send(draft _: Draft) async throws -> SendResult { SendResult() }

    func calendarEvent(from _: String) async throws -> CalendarEvent {
        throw MailBackendError.notSupported(capabilities)
    }

    func replyToCalendarInvite(messageID _: String, response _: AttendeeState) async throws {}
    func subscribeToChanges() -> AsyncStream<MailEvent> { AsyncStream { $0.finish() } }

    func sourceID(for mailbox: Mailbox) -> MailSourceID {
        MailSourceID(accountID: account.id, mailboxID: mailbox.id)
    }

    func extensionService<Service>(_: Service.Type) -> Service? { nil }
}
