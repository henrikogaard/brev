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
@testable import BrevDesign
@testable import BrevMail
import Foundation
import SwiftUI
import Testing

@Suite("Message list updates", .serialized)
@MainActor
struct MessageListUpdatesTests {
    // A value left out of these comparisons would change without the list or the row showing it.

    @Test("a row compares every value it is given, apart from its actions")
    func rowComparesEveryValue() throws {
        let source = try String(contentsOf: Self.source("MessageListRowUpdates.swift"), encoding: .utf8)
        for name in Self.givenValues(of: row(header())) where !MessageListRow.uncomparedProperties.contains(name) {
            #expect(source.contains("lhs.\(name)"), "MessageListRow does not compare \(name)")
        }
    }

    @Test("both lists name every value the window gives them")
    func listsNameEveryValue() {
        #expect(Set(MessageListView.inputs.map(\.name)) == Self.givenValues(of: folderList()))
        #expect(Set(UnifiedInboxListView.inputs.map(\.name)) == Self.givenValues(of: unifiedList()))
    }

    @Test("a row changes with what it shows and not with a new closure")
    func rowEquality() {
        #expect(row(header()) == row(header()))
        #expect(row(header()) != row(header(isRead: true)))
        #expect(row(header()) != row(header(), isSelected: true))
    }

    @Test("reading a message leaves a list with a shared count alone")
    func unreadCountIsNotTheListsBusiness() {
        let count = MailListUnreadCount()
        #expect(folderList(unread: 5, count: count) == folderList(unread: 4, count: count))
        #expect(unifiedList(unread: 5, count: count) == unifiedList(unread: 4, count: count))
        // Without the shared count the list shows the folder's own.
        #expect(folderList(unread: 5) != folderList(unread: 4))
        #expect(unifiedList(unread: 5) != unifiedList(unread: 4))
    }

    @Test("a list follows its folder, its accounts and what is allowed")
    func listEquality() {
        let count = MailListUnreadCount()
        let list = folderList(count: count)
        #expect(list != folderList(count: count, total: 11))
        #expect(list != folderList(count: count, name: "Renamed"))
        #expect(list != folderList(count: count, isWorkBlocked: true))
        let source = MailSourceID(accountID: "account", mailboxID: "work")
        let done = LocalMessageDone(messageID: SourceMessageID(sourceID: source, messageID: "m"))
        #expect(list != folderList(count: count, workflow: LocalMessageWorkflowState(doneMessages: [done])))
        #expect(unifiedList(count: count) != unifiedList(count: count, name: "Renamed"))
    }

    @Test("actions reach the newest list while it shows, and nothing is kept once it is gone")
    func newestList() {
        let newest = MessageListNewest<Text>()
        newest.update(Text(verbatim: "before it shows"))
        #expect(newest.list == nil)
        newest.appear(Text(verbatim: "first"))
        newest.update(Text(verbatim: "second"))
        #expect(newest.list == Text(verbatim: "second"))
        newest.disappear()
        #expect(newest.list == nil)
    }

    @Test("the time shares the sender's line until the name would get less than its minimum")
    func senderLine() {
        let line = MessageListSenderLine(senderMinimumWidth: 96, spacing: 4)
        #expect(line.sharesLine(tail: 60, in: 160))
        #expect(!line.sharesLine(tail: 60, in: 159))
    }

    @Test("a hairline is one pixel, and never less than half a point", arguments: [(1.0, 1.0), (2.0, 0.5), (3.0, 0.5)])
    func hairline(scale: CGFloat, points: CGFloat) {
        #expect(BrevHairline.thickness(displayScale: scale) == points)
    }

    #if os(macOS)
    @Test("older mail waits for the scroll to stop, unless the list is nearly at its end", .timeLimit(.minutes(1)))
    func pageWaitsForPause() async {
        let viewport = MessageListViewport()
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let document = FlippedView(frame: CGRect(x: 0, y: 0, width: 100, height: 1000))
        let marker = NSView(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        document.addSubview(marker)
        scroll.documentView = document
        window.contentView = scroll
        viewport.register(marker, id: "message")

        var checks = 0
        await viewport.waitForScrollToPause { checks += 1; return checks < 3 }
        #expect(checks == 3)

        scroll.contentView.scroll(to: CGPoint(x: 0, y: 880))
        checks = 0
        await viewport.waitForScrollToPause { checks += 1; return true }
        #expect(checks == 1)
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
    #endif

    // MARK: - Fixtures

    private let navigation = MailNavigationState()
    private let backend = FirstPageCountingBackend(
        folder: Folder(id: "inbox", name: "Inbox", role: .inbox), headers: [], pageSize: nil
    )

    /// The stored values a view gets from outside, without the state it keeps itself.
    private static func givenValues(of view: some View) -> Set<String> {
        Set(Mirror(reflecting: view).children.compactMap { child in
            let isOwnState = child.value is any DynamicProperty && child.label != "_navigation"
            return isOwnState ? nil : child.label
        })
    }

    private static func source(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/BrevMail/\(name)")
    }

    private var actions: MailComposePresentationActions {
        MailComposePresentationActions(newMessage: {}, reply: { _ in }, replyAll: { _ in }, forward: { _ in })
    }

    private func header(isRead: Bool = false) -> MessageHeader {
        MessageHeader(
            id: "m", threadID: "t", folderID: "inbox",
            from: Correspondent(name: "Ada", email: "ada@example.com"), to: [], subject: "Subject",
            snippet: "Preview", date: Date(timeIntervalSince1970: 1_700_000_000), isRead: isRead
        )
    }

    private func row(_ header: MessageHeader, isSelected: Bool = false) -> MessageListRow {
        MessageListRow(
            header: header, threadCount: 1, isSelected: isSelected, isChecked: false,
            isInSelectionMode: false, isPinned: false, isThreadExpanded: false,
            showAvatar: false, previewLineCount: 1, fontFamily: .system, textSize: .medium,
            density: .compact, showsAbsoluteArrivalTime: false, sourceContext: nil,
            isBlockedSender: false, hasFollowUp: false,
            onActivate: {}, onToggleCheck: {}, onToggleThread: {}
        )
    }

    private func folder(_ name: String, unread: Int, total: Int) -> Folder {
        Folder(id: "inbox", name: name, role: .inbox, unreadCount: unread, totalCount: total)
    }

    private func folderList(
        unread: Int = 5, count: MailListUnreadCount? = nil, total: Int = 10, name: String = "Inbox",
        isWorkBlocked: Bool = false, workflow: LocalMessageWorkflowState = .defaults
    ) -> MessageListView {
        let folder = folder(name, unread: unread, total: total)
        return MessageListView(
            navigation: navigation, backend: backend, folder: folder, unreadCount: count, allFolders: [folder],
            localMessageWorkflowState: .constant(workflow), isWorkBlocked: isWorkBlocked, composeActions: actions
        )
    }

    private func unifiedList(
        unread: Int = 5, count: MailListUnreadCount? = nil, name: String = "Inbox"
    ) -> UnifiedInboxListView {
        let account = BrevAccount(id: "account", displayName: "Account", emailAddress: "test@example.com")
        let mailbox = Mailbox(id: "work", email: "test@example.com", displayName: "Work", isPrimary: true)
        let section = MailSourceSection(
            id: .init(accountID: account.id, mailboxID: mailbox.id), account: account, mailbox: mailbox,
            folders: [folder(name, unread: unread, total: 10)]
        )
        return UnifiedInboxListView(
            navigation: navigation, backends: [backend], sourceSections: [section], unreadCount: count,
            isWorkBlocked: false, composeActions: actions
        )
    }
}
