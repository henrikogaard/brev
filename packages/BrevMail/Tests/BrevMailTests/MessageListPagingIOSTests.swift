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

#if os(iOS)
import BrevBackend
@testable import BrevMail
import SwiftUI
import Testing
import UIKit

/// Loads older mail and refreshes the list in a phone window, where a page only comes by scrolling.
@Suite("Message list paging on iOS", .serialized)
@MainActor
struct MessageListPagingIOSTests {
    @Test("appending an older page preserves a visible row and its offset")
    func tailAppendKeepsReadingPosition() async throws {
        let ids = (0 ..< 160).map { "m\($0)" }
        let list = PhoneList(ids: ids, pageSize: 80)
        defer { list.close() }
        let (gate, release) = AsyncStream<Void>.makeStream()
        list.backend.olderPageGate = gate
        defer { release.finish() }
        await list.render { list.shows(ids.prefix(80)) }
        try #require(list.shows(ids.prefix(80)))
        try #require(list.backend.olderPageFetchCount == 0)

        // UIKit revises the estimated content height as it measures rows.
        // Stop scrolling as soon as the list requests the next page, then
        // measure the settled viewport before allowing that page to arrive.
        await list.render {
            if list.backend.olderPageFetchCount > 0 { return true }
            list.scrollToEnd()
            return false
        }
        try #require(list.backend.olderPageFetchCount == 1)
        await list.settle()
        try #require(list.shows(ids.prefix(80)))
        let anchor = try #require(list.visibleAnchor())
        release.finish()
        await list.render { list.shows(ids) }
        try #require(list.shows(ids))
        await list.settle()
        #expect(list.backend.olderPageFetchCount == 1)
        let offset = try #require(list.screenOffset(of: anchor.id))
        #expect(abs(offset - anchor.offset) <= 1)
    }

    @Test("scrolling to the end loads one older page at a time until the folder ends")
    func scrollingLoadsOlderPages() async throws {
        // A page has far more rows than a phone shows, so only scrolling reaches the next one.
        let ids = (0 ..< 200).map { "m\($0)" }
        let list = PhoneList(ids: ids, pageSize: 80)
        defer { list.close() }
        await list.render { list.shows(ids.prefix(80)) }
        try #require(list.shows(ids.prefix(80)))
        await list.settle()
        #expect(list.loadedIDs.count == 80, "the list loaded older mail before anyone scrolled")

        for loaded in [160, 200] {
            await list.render {
                guard !list.shows(ids.prefix(loaded)) else { return true }
                // Once the new mail is there, another scroll would ask for the page after it.
                if list.loadedIDs.count < loaded { list.scrollToEnd() }
                return false
            }
            #expect(list.shows(ids.prefix(loaded)))
            await list.settle()
            #expect(list.loadedIDs == Array(ids.prefix(loaded)))
        }
    }

    @available(iOS 18, *)
    @Test("a failed refresh keeps the rows and says why until a refresh succeeds")
    func failedRefreshKeepsRows() async throws {
        let recorder = TextRecorder()
        let list = PhoneList(ids: ["a", "b", "c"], pageSize: 2, recorder: recorder)
        defer { list.close() }
        let failure = MailBackendError.backendSpecific(message: "The server is busy")
        let notice = try Self.notice(for: failure)
        func showsNotice() -> Bool {
            notice.allSatisfy { text in recorder.prints.contains { $0.matches(text) } }
        }
        await list.render { list.shows(["a", "b", "c"]) }
        try #require(list.shows(["a", "b", "c"]))
        #expect(!showsNotice())

        list.backend.firstPageError = failure
        list.backend.rejectFirstPage = true
        list.navigation.requestReload()
        await list.render { showsNotice() }
        #expect(showsNotice(), "\(notice) missing from \(recorder.prints)")
        #expect(list.shows(["a", "b", "c"]))

        list.backend.rejectFirstPage = false
        list.backend.insertNewest("new")
        list.navigation.requestReload()
        await list.render { list.shows(["new", "a", "b", "c"]) && !showsNotice() }
        #expect(list.shows(["new", "a", "b", "c"]))
        #expect(!showsNotice())
    }

    @Test("a long sender name keeps the time on its line while selecting", arguments: [false, true])
    func longSenderKeepsRowHeight(isCompactWidth: Bool) {
        // From a narrow iPhone to the list column of an iPad.
        for width in stride(from: 320, through: 440, by: 20) as StrideThrough<CGFloat> {
            let short = Self.selectionRowHeight(sender: "Sigrid", width: width, isCompactWidth: isCompactWidth)
            let long = Self.selectionRowHeight(
                sender: "Hemsedal Cabin Owners and Harbour View Residents", width: width, isCompactWidth: isCompactWidth
            )
            #expect(short > 0)
            #expect(long == short, "the row grew at \(width) pt")
        }
    }

    private static func selectionRowHeight(sender: String, width: CGFloat, isCompactWidth: Bool) -> CGFloat {
        let date = Date(timeIntervalSince1970: 1_779_960_600)
        let row = MessageListRow(
            header: MessageHeader(
                id: "m1", threadID: "t1", folderID: "inbox",
                from: Correspondent(name: sender, email: "fixture@example.org"),
                subject: "Board meeting", snippet: "The agenda is attached.", date: date, isRead: false
            ),
            threadCount: 1, isSelected: false, isChecked: false, isInSelectionMode: true, isPinned: false,
            isThreadExpanded: false, showAvatar: true, previewLineCount: 1, isCompactWidth: isCompactWidth,
            fontFamily: .system, textSize: .medium, density: .comfortable, showsAbsoluteArrivalTime: true,
            sourceContext: nil, isBlockedSender: false, hasFollowUp: false, referenceDate: date,
            onActivate: {}, onToggleCheck: {}, onToggleThread: {}
        )
        return UIHostingController(rootView: row)
            .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    /// The message and the Try Again button of the list's error banner as a phone lays them out.
    @available(iOS 18, *)
    private static func notice(for error: any Error) throws -> [TextPrint] {
        let status = MessageListStatusBannerState()
        status.setMutationError(MessageListPresentation.refreshErrorStatus(for: error))
        let recorder = TextRecorder()
        let window = PhoneList.window(
            MessageListMutationErrorBanner(statusState: status, onRetry: {}).recordingText(in: recorder)
        )
        defer { PhoneList.dismiss(window) }
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        try #require(!recorder.prints.isEmpty)
        return recorder.prints
    }
}

/// A `MessageListView` in a phone-sized window.
@MainActor
private struct PhoneList {
    let backend: FirstPageCountingBackend
    let navigation = MailNavigationState()
    private let window: UIWindow

    init(ids: [String], pageSize: Int, recorder: TextRecorder? = nil) {
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let headers = ids.enumerated().map { index, id in
            MessageHeader(id: id, threadID: id, folderID: folder.id,
                          from: Correspondent(email: "fixture@example.org"),
                          subject: id, snippet: "", date: Date(timeIntervalSince1970: Double(10000 - index)),
                          isRead: false)
        }
        backend = FirstPageCountingBackend(folder: folder, headers: headers, pageSize: pageSize)
        let source = MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
        navigation.selectedFolderID = folder.id
        navigation.selectedSourceID = source
        let list = MessageListView(
            navigation: navigation, backend: backend, sourceID: source,
            folder: folder, allFolders: [folder],
            localMessageWorkflowState: .constant(.defaults),
            composeActions: MailComposePresentationActions(
                newMessage: {}, reply: { _ in }, replyAll: { _ in }, forward: { _ in }
            )
        )
        if #available(iOS 18, *), let recorder {
            window = Self.window(list.recordingText(in: recorder))
        } else {
            window = Self.window(list)
        }
    }

    var loadedIDs: [String] { navigation.currentFolderHeaders.map(\.id) }

    /// Counts the rows of the list on screen, date headers included.
    var rowCount: Int {
        guard let table else { return 0 }
        return (0 ..< table.numberOfSections).reduce(0) { $0 + table.numberOfItems(inSection: $1) }
    }

    /// Whether exactly these messages are loaded and the list has a row for each of them.
    func shows(_ ids: some Collection<String>) -> Bool {
        loadedIDs == Array(ids) && rowCount >= ids.count && table?.visibleCells.isEmpty == false
    }

    /// The fixture contains one date group. A middle cell survives the
    /// removal of the continuation footer when the last page arrives.
    func visibleAnchor() -> (id: IndexPath, offset: CGFloat)? {
        guard let table else { return nil }
        let visible = table.indexPathsForVisibleItems.sorted()
        guard !visible.isEmpty else { return nil }
        let id = visible[visible.count / 2]
        guard let offset = screenOffset(of: id) else { return nil }
        return (id, offset)
    }

    func screenOffset(of id: IndexPath) -> CGFloat? {
        guard let table, let cell = table.cellForItem(at: id) else { return nil }
        return cell.convert(cell.bounds, to: window).minY
    }

    func scrollToEnd() {
        guard let table else { return }
        let end = table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.height
        table.setContentOffset(CGPoint(x: 0, y: max(end, -table.adjustedContentInset.top)), animated: false)
        table.layoutIfNeeded()
    }

    /// Lays out and gives up the main actor, which the list's own work needs, for at most twenty seconds.
    func render(until condition: () -> Bool) async {
        for _ in 0 ..< 1000 {
            window.layoutIfNeeded()
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Leaves room for a load that should not start; nothing signals that one did not.
    func settle() async {
        for _ in 0 ..< 20 {
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func close() { Self.dismiss(window) }

    static func window(_ view: some View) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return window
    }

    static func dismiss(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private var table: UICollectionView? {
        var views: [UIView] = [window]
        while let view = views.popLast() {
            if let table = view as? UICollectionView { return table }
            views += view.subviews
        }
        return nil
    }
}
#endif
