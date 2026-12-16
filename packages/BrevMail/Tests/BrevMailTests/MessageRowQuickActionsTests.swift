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

@Suite("MessageRowQuickActions")
struct MessageRowQuickActionsTests {
    @Test("a mailbox with an archive folder offers Archive, Delete, Flag and Read in that order")
    func fullInventory() {
        #expect(MessageRowQuickActions.available(canArchive: true) == [.archive, .delete, .toggleFlag, .toggleRead])
    }

    @Test("Archive is hidden when the account has no archive folder")
    func archiveFollowsCapability() {
        #expect(MessageRowQuickActions.available(canArchive: false) == [.delete, .toggleFlag, .toggleRead])
    }

    @Test("Archive needs an archive folder and is hidden for a row already in it")
    func archiveHiddenInArchiveFolder() {
        #expect(MessageRowQuickActions.canArchive(folderID: "inbox", archiveFolderID: "archive"))
        #expect(!MessageRowQuickActions.canArchive(folderID: "archive", archiveFolderID: "archive"))
        #expect(!MessageRowQuickActions.canArchive(folderID: "inbox", archiveFolderID: nil))
    }

    #if os(macOS)
    @Test("a double-click on a quick-action button never opens the row's window")
    @MainActor
    func doubleClickOnBarIsSwallowed() {
        let pointer = MessageRowQuickActionPointer()
        #expect(pointer.allowsRowDoubleClick)
        pointer.pointerEntered(bar: "a")
        #expect(!pointer.allowsRowDoubleClick)
        // Another bar leaving or disappearing does not clear the bar under the pointer.
        pointer.pointerLeft(bar: "b")
        #expect(!pointer.allowsRowDoubleClick)
        pointer.pointerLeft(bar: "a")
        #expect(pointer.allowsRowDoubleClick)
        // A bar that disappears under the pointer (row archived) never leaves double-click blocked.
        pointer.pointerEntered(bar: "c")
        pointer.pointerLeft(bar: "c")
        #expect(pointer.allowsRowDoubleClick)
    }
    #endif

    @Test("titles reuse the context-menu wording and follow the message state")
    func titlesFollowState() {
        let unread = Self.header(isRead: false, isFlagged: false)
        let readFlagged = Self.header(isRead: true, isFlagged: true)
        #expect(MessageRowQuickAction.archive.title(for: unread) == "Archive")
        #expect(MessageRowQuickAction.delete.title(for: unread) == "Delete")
        #expect(MessageRowQuickAction.toggleFlag.title(for: unread) == MessageCommandPresentation.flagToggleTitle(for: unread))
        #expect(MessageRowQuickAction.toggleFlag.title(for: readFlagged) == "Unflag")
        #expect(MessageRowQuickAction.toggleRead.title(for: unread) == "Mark as Read")
        #expect(MessageRowQuickAction.toggleRead.title(for: readFlagged) == "Mark as Unread")
    }

    @Test("symbols follow the message state")
    func symbolsFollowState() {
        let unread = Self.header(isRead: false, isFlagged: false)
        let readFlagged = Self.header(isRead: true, isFlagged: true)
        #expect(MessageRowQuickAction.archive.symbolName(for: unread) == "archivebox")
        #expect(MessageRowQuickAction.delete.symbolName(for: unread) == "trash")
        #expect(MessageRowQuickAction.toggleFlag.symbolName(for: unread) == "flag")
        #expect(MessageRowQuickAction.toggleFlag.symbolName(for: readFlagged) == "flag.slash")
        #expect(MessageRowQuickAction.toggleRead.symbolName(for: unread) == "envelope.open")
        #expect(MessageRowQuickAction.toggleRead.symbolName(for: readFlagged) == "envelope.badge")
    }

    @Test("the bar shows only on a hovered row outside selection mode")
    func barVisibility() {
        #expect(MessageRowQuickActions.showsBar(isHovered: true, isInSelectionMode: false, hasActions: true))
        #expect(!MessageRowQuickActions.showsBar(isHovered: false, isInSelectionMode: false, hasActions: true))
        #expect(!MessageRowQuickActions.showsBar(isHovered: true, isInSelectionMode: true, hasActions: true))
        #expect(!MessageRowQuickActions.showsBar(isHovered: true, isInSelectionMode: false, hasActions: false))
    }

    @Test("a click never fires while the list is live scrolling or a mutation blocks actions")
    func triggerGuard() {
        #expect(MessageRowQuickActions.canTrigger(isEnabled: true, isLiveScrolling: false))
        #expect(!MessageRowQuickActions.canTrigger(isEnabled: true, isLiveScrolling: true))
        #expect(!MessageRowQuickActions.canTrigger(isEnabled: false, isLiveScrolling: false))
    }

    private static func header(isRead: Bool, isFlagged: Bool) -> MessageHeader {
        MessageHeader(
            id: "m",
            threadID: "t",
            folderID: "inbox",
            from: Correspondent(name: "Ada", email: "ada@example.org"),
            subject: "Subject",
            snippet: "",
            date: Date(timeIntervalSince1970: 0),
            isRead: isRead,
            isFlagged: isFlagged
        )
    }
}
