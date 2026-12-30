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
import BrevThemes
import Foundation
import Observation
import Testing

@Suite("MailNavigationState")
@MainActor
struct MailNavigationStateTests {
    @Test("automatic selection and indexed navigation agree on the first occurrence")
    func automaticSelection() {
        let rows = [
            Self.makeHeader(id: "a", threadID: "first"),
            Self.makeHeader(id: "b", threadID: "other"),
            Self.makeHeader(id: "a", threadID: "duplicate")
        ]
        let state = MailNavigationState()
        state.replaceCurrentFolderHeaders(rows, selectFirstIfNeeded: true)
        #expect(state.selectedHeader == rows.first)
        #expect(state.pageMembership(for: rows)("b"))
        state.selectedMessageID = "b"
        #expect(state.selectedHeader == rows[1])
        state.selectedMessageID = "a"
        #expect(state.selectedHeader == rows.first)
        #expect(state.selectedThreadHeaders == [rows[0]])
    }

    @Test("an indexed tail keeps the shared folder buffer and respects filtered and concurrent changes")
    func adoptIndexedTail() {
        let rows = [Self.makeHeader(id: "a", threadID: "t"), Self.makeHeader(id: "b")]
        let state = MailNavigationState(selectedMessageID: "a", currentFolderHeaders: rows)
        let previous = state.pageMembership(for: rows)
        let extended = rows + [Self.makeHeader(id: "c", threadID: "t")]
        state.adoptAppendedHeaders(extended, after: rows)
        #expect(state.currentFolderHeaders.sharesRetainedBuffer(with: extended))
        #expect(state.selectedThreadHeaders.map(\.id) == ["a", "c"])
        #expect(!previous("c"))
        #expect(state.pageMembership(for: extended)("c"))
        #expect(!state.pageMembership(for: [rows[0]])("b"))
        state.selectedMessageID = "c"
        #expect(state.selectedHeader?.id == "c")
    }

    @Test("Home keeps the reader tied to its account without changing the Today filter")
    func homeSelection() {
        let state = MailNavigationState(searchText: "old query")
        let source = MailSourceID(accountID: "work", mailboxID: "work")
        state.selectHome()
        #expect(state.isHomeSelected)
        #expect(!state.hasActiveSearch)
        #expect(!state.isAwaitingFolderHeaders)
        let header = Self.makeHeader(id: "message")
        state.selectMessage(header, in: source, headers: [header])
        #expect(state.isHomeSelected)
        #expect(state.selectedSourceID == source)
        #expect(state.selectedHeader == header)
        state.reconcileReaderSources([])
        #expect(state.isHomeSelected)
        #expect(state.selectedHeader == nil)
        state.selectSmartView(folderID: MailNavigationState.todaySmartViewFolderID)
        #expect(state.isTodaySmartViewSelected)
        #expect(!state.isHomeSelected)
        state.selectUnifiedInbox()
        #expect(state.isUnifiedInboxSelected)
    }

    @Test("Reading focus follows navigation and ends with the selection")
    func readerTools() {
        let state = MailNavigationState(selectedMessageID: "a")
        state.isReadingFocused = true
        state.isFindingInMessage = true
        state.selectedMessageID = "b"
        #expect(state.isReadingFocused)
        #expect(!state.isFindingInMessage)
        state.selectedMessageID = nil
        #expect(!state.isReadingFocused)
    }

    @Test("a row selection repairs cleared reader headers without changing folder scope")
    func rowSelectionRestoresReaderContext() {
        let source = MailSourceID(accountID: "work", mailboxID: "work")
        let state = MailNavigationState(selectedSourceID: source, selectedFolderID: "search-folder")
        let header = Self.makeHeader(id: "message")
        state.selectMessage(header, from: [header])
        #expect(state.selectedHeader == header)
        #expect(state.selectedSourceID == source)
        #expect(state.selectedFolderID == "search-folder")
    }

    @Test("excluding the reader account preserves the collection and clears its private content")
    func excludedReaderIsCleared() {
        let state = MailNavigationState()
        let source = MailSourceID(accountID: "work", mailboxID: "work")
        let header = Self.makeHeader(id: "message")
        state.selectUnifiedInbox()
        state.selectMessage(header, in: source, headers: [header])
        state.reconcileReaderSources([])
        #expect(state.isUnifiedInboxSelected)
        #expect(state.selectedSourceID == nil)
        #expect(state.selectedHeader == nil)
        #expect(state.currentFolderHeaders.isEmpty)
    }

    @Test("reading a unified message preserves the collection and routes the reader to its owner")
    func readingUnifiedMessagePreservesCollection() {
        let state = MailNavigationState()
        let source = MailSourceID(accountID: "work", mailboxID: "work")
        let header = Self.makeHeader(id: "message")
        state.selectUnifiedInbox()
        state.selectMessage(header, in: source, headers: [header])
        #expect(state.isUnifiedInboxSelected)
        #expect(state.selectedSourceID == source)
        #expect(state.selectedHeader == header)
        state.selectFolder("sent", in: source)
        #expect(!state.isUnifiedInboxSelected)
    }

    @Test("reading a saved search result preserves the saved search")
    func readingSavedSearchPreservesCollection() {
        let state = MailNavigationState()
        let source = MailSourceID(accountID: "work", mailboxID: "work")
        let header = Self.makeHeader(id: "message")
        state.selectSavedSearch(id: "invoices")
        state.selectMessage(header, in: source, headers: [header])
        #expect(state.selectedSavedSearchID == "invoices")
        state.selectFlaggedSmartView()
        state.selectMessage(header, in: source, headers: [header])
        #expect(state.isFlaggedSmartViewSelected)
    }

    @Test("selectedHeader returns nil when no selection is set")
    func selectedHeaderNilWithoutSelection() {
        let state = MailNavigationState()
        #expect(state.selectedHeader == nil)
    }

    @Test("selectedHeader resolves against currentFolderHeaders")
    func selectedHeaderResolvesAgainstLoadedHeaders() async throws {
        let backend = MockBackend()
        let folders = try await backend.folders()
        let inbox = try #require(folders.first { $0.role == .inbox })
        let page = try await backend.messages(in: inbox, pageToken: nil)
        let target = try #require(page.headers.first)

        let state = MailNavigationState(
            selectedFolderID: inbox.id,
            selectedMessageID: target.id,
            currentFolderHeaders: page.headers
        )

        #expect(state.selectedHeader?.id == target.id)
    }

    @Test("requestReload increments the reload request id")
    func requestReloadIncrementsReloadRequestID() {
        let state = MailNavigationState()
        let first = state.reloadRequestID

        state.requestReload()

        #expect(state.reloadRequestID == first + 1)
    }

    @Test("outbox metadata does not reload a workspace without a selected physical folder")
    func outboxEventDoesNotReloadUnifiedWorkspace() {
        let state = MailNavigationState()
        let original = state.reloadRequestID
        state.requestReloadIfVisibleFolderChanged(.outboxChanged)
        #expect(state.reloadRequestID == original)
    }

    @Test("visible folder change events request a reload")
    func visibleFolderEventsRequestReload() {
        let state = MailNavigationState(selectedFolderID: "sent")
        let first = state.reloadRequestID

        state.requestReloadIfVisibleFolderChanged(
            .messagesAdded(folderID: "sent", messageIDs: ["m1"])
        )

        #expect(state.reloadRequestID == first + 1)
    }

    @Test("unrelated folder change events do not request a reload")
    func unrelatedFolderEventsDoNotRequestReload() {
        let state = MailNavigationState(selectedFolderID: "inbox")
        let first = state.reloadRequestID

        state.requestReloadIfVisibleFolderChanged(
            .messagesAdded(folderID: "sent", messageIDs: ["m1"])
        )

        #expect(state.reloadRequestID == first)
    }

    @Test("mailbox switch reset clears mailbox-scoped navigation")
    func mailboxSwitchResetClearsMailboxScopedNavigation() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let sourceID = MailSourceID(accountID: "account-1", mailboxID: "mailbox-1")
        let state = MailNavigationState(
            selectedSourceID: sourceID,
            selectedFolderID: "inbox",
            selectedMessageID: first.id,
            searchText: "invoice",
            presentedSheet: .themePicker,
            currentFolderHeaders: [first, second],
            bulkSelection: [first.id, second.id],
            reloadRequestID: 4
        )

        state.resetForMailboxSwitch()

        #expect(state.selectedSourceID == nil)
        #expect(state.selectedFolderID == nil)
        #expect(state.selectedMessageID == nil)
        #expect(state.currentFolderHeaders.isEmpty)
        #expect(state.bulkSelection.isEmpty)
        #expect(state.searchText == "invoice")
        #expect(state.presentedSheet == .themePicker)
        #expect(state.reloadRequestID == 4)
    }

    @Test("selecting a source folder clears message-scoped state")
    func selectingSourceFolderClearsMessageScopedState() {
        let oldHeader = Self.makeHeader(id: "old")
        let sourceID = MailSourceID(accountID: "account-1", mailboxID: "mailbox-1")
        let state = MailNavigationState(
            selectedMessageID: oldHeader.id,
            currentFolderHeaders: [oldHeader],
            bulkSelection: [oldHeader.id]
        )

        state.selectFolder("inbox", in: sourceID)

        #expect(state.selectedSourceID == sourceID)
        #expect(state.selectedFolderID == "inbox")
        #expect(state.selectedMessageID == nil)
        #expect(state.currentFolderHeaders.isEmpty)
        #expect(state.bulkSelection.isEmpty)
    }

    @Test("removing the selected header selects the next visible header")
    func removeSelectedHeaderSelectsNextVisibleHeader() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let third = Self.makeHeader(id: "third")
        let state = MailNavigationState(
            selectedMessageID: second.id,
            currentFolderHeaders: [first, second, third]
        )

        state.removeHeaders(ids: [second.id])

        #expect(state.selectedMessageID == third.id)
        #expect(state.currentFolderHeaders.map(\.id) == [first.id, third.id])
    }

    @Test("removing the last selected header selects the previous visible header")
    func removeLastSelectedHeaderSelectsPreviousVisibleHeader() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let state = MailNavigationState(
            selectedMessageID: second.id,
            currentFolderHeaders: [first, second]
        )

        state.removeHeaders(ids: [second.id])

        #expect(state.selectedMessageID == first.id)
        #expect(state.currentFolderHeaders.map(\.id) == [first.id])
    }

    @Test("removing the selection plus an earlier row selects the next survivor, not past it")
    func removeSelectionWithEarlierRowSelectsNextSurvivor() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let third = Self.makeHeader(id: "third")
        let fourth = Self.makeHeader(id: "fourth")
        let fifth = Self.makeHeader(id: "fifth")
        let state = MailNavigationState(
            selectedMessageID: third.id,
            currentFolderHeaders: [first, second, third, fourth, fifth]
        )

        // Removing an earlier row in the same batch used to shift the saved
        // index, so the selection jumped past `fourth` to `fifth`.
        state.removeHeaders(ids: [first.id, third.id])

        #expect(state.selectedMessageID == fourth.id)
        #expect(state.currentFolderHeaders.map(\.id) == [second.id, fourth.id, fifth.id])
    }

    @Test("removing the selection and every later row falls back to the last survivor")
    func removeSelectionAndTailFallsBackToLastSurvivor() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let third = Self.makeHeader(id: "third")
        let state = MailNavigationState(
            selectedMessageID: second.id,
            currentFolderHeaders: [first, second, third]
        )

        state.removeHeaders(ids: [second.id, third.id])

        #expect(state.selectedMessageID == first.id)
        #expect(state.currentFolderHeaders.map(\.id) == [first.id])
    }

    @Test("removing a conversation goes down the list, not to an older message of a conversation above it")
    func removeSelectionSkipsOlderMessagesOfConversationsAbove() {
        let newest = Self.makeHeader(id: "newest", threadID: "cabin")
        let bill = Self.makeHeader(id: "bill")
        let older = Self.makeHeader(id: "older", threadID: "cabin")
        let next = Self.makeHeader(id: "next")
        let headers = [newest, bill, older, next]

        for (groups, expected) in [(true, next.id), (false, older.id)] {
            let removed = MailNavigationState(selectedMessageID: bill.id, currentFolderHeaders: headers)
            removed.listGroupsConversations = groups
            removed.removeHeaders(ids: [bill.id])
            #expect(removed.selectedMessageID == expected)

            let replaced = MailNavigationState(selectedMessageID: bill.id, currentFolderHeaders: headers)
            replaced.listGroupsConversations = groups
            replaced.replaceCurrentFolderHeaders([newest, older, next])
            #expect(replaced.selectedMessageID == expected)
        }
    }

    @Test("removing the bottom conversation selects the newest message of the one above it")
    func removeBottomConversationSelectsNewestMessageAbove() {
        let newest = Self.makeHeader(id: "newest", threadID: "cabin")
        let bill = Self.makeHeader(id: "bill")
        let older = Self.makeHeader(id: "older", threadID: "cabin")
        let state = MailNavigationState(selectedMessageID: bill.id, currentFolderHeaders: [newest, bill, older])
        state.listGroupsConversations = true

        state.removeHeaders(ids: [bill.id])

        #expect(state.selectedMessageID == newest.id)
    }

    @Test("removing one message of an open conversation stays in it")
    func removeMessageStaysInItsConversation() {
        let newest = Self.makeHeader(id: "newest", threadID: "cabin")
        let middle = Self.makeHeader(id: "middle", threadID: "cabin")
        let oldest = Self.makeHeader(id: "oldest", threadID: "cabin")
        let next = Self.makeHeader(id: "next")
        let state = MailNavigationState(
            selectedMessageID: middle.id, currentFolderHeaders: [newest, middle, oldest, next]
        )
        state.listGroupsConversations = true

        state.removeHeaders(ids: [middle.id])

        #expect(state.selectedMessageID == oldest.id)
    }

    @Test("search results start at the top when the selected message isn't among them")
    func searchResultsStartAtTheTop() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let third = Self.makeHeader(id: "third")
        let state = MailNavigationState(selectedMessageID: second.id, currentFolderHeaders: [first, second, third])

        state.replaceCurrentFolderHeaders([first, third], startsAtTop: true)
        #expect(state.selectedMessageID == first.id)

        state.selectedMessageID = third.id
        state.replaceCurrentFolderHeaders([first, third], startsAtTop: true)
        #expect(state.selectedMessageID == third.id)
    }

    @Test("removing the only selected header clears selection")
    func removeOnlySelectedHeaderClearsSelection() {
        let only = Self.makeHeader(id: "only")
        let state = MailNavigationState(
            selectedMessageID: only.id,
            currentFolderHeaders: [only]
        )

        state.removeHeaders(ids: [only.id])

        #expect(state.selectedMessageID == nil)
        #expect(state.currentFolderHeaders.isEmpty)
    }

    @Test("replacing headers preserves an existing selected header")
    func replaceHeadersPreservesExistingSelectedHeader() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let state = MailNavigationState(
            selectedMessageID: second.id,
            currentFolderHeaders: [first, second]
        )

        state.replaceCurrentFolderHeaders([second, first])

        #expect(state.selectedMessageID == second.id)
        #expect(state.currentFolderHeaders.map(\.id) == [second.id, first.id])
    }

    @Test("replacing headers can select the first header when no message is selected")
    func replaceHeadersCanSelectFirstHeaderWhenNoMessageIsSelected() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let state = MailNavigationState(selectedMessageID: nil)

        state.replaceCurrentFolderHeaders([first, second], selectFirstIfNeeded: true)

        #expect(state.selectedMessageID == first.id)
        #expect(state.currentFolderHeaders.map(\.id) == [first.id, second.id])
    }

    @Test("replacing headers keeps nil selection by default")
    func replaceHeadersKeepsNilSelectionByDefault() {
        let first = Self.makeHeader(id: "first")
        let state = MailNavigationState(selectedMessageID: nil)

        state.replaceCurrentFolderHeaders([first])

        #expect(state.selectedMessageID == nil)
        #expect(state.currentFolderHeaders.map(\.id) == [first.id])
    }

    @Test("replacing headers advances stale selection to the next loaded header")
    func replaceHeadersAdvancesStaleSelectionToNextLoadedHeader() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let third = Self.makeHeader(id: "third")
        let state = MailNavigationState(
            selectedMessageID: second.id,
            currentFolderHeaders: [first, second, third]
        )

        state.replaceCurrentFolderHeaders([first, third])

        #expect(state.selectedMessageID == third.id)
        #expect(state.currentFolderHeaders.map(\.id) == [first.id, third.id])
    }

    @Test("replacing headers falls back to previous header when stale selection was last")
    func replaceHeadersFallsBackToPreviousWhenStaleSelectionWasLast() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let state = MailNavigationState(
            selectedMessageID: second.id,
            currentFolderHeaders: [first, second]
        )

        state.replaceCurrentFolderHeaders([first])

        #expect(state.selectedMessageID == first.id)
    }

    @Test("replacing headers clears stale selection when no headers remain")
    func replaceHeadersClearsStaleSelectionWhenNoHeadersRemain() {
        let only = Self.makeHeader(id: "only")
        let state = MailNavigationState(
            selectedMessageID: only.id,
            currentFolderHeaders: [only]
        )

        state.replaceCurrentFolderHeaders([])

        #expect(state.selectedMessageID == nil)
    }

    @Test("appending paginated headers never invalidates selectedHeader observers while header edits do")
    func appendingHeadersDoesNotInvalidateSelectedHeaderObservers() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let state = MailNavigationState(
            selectedMessageID: first.id,
            currentFolderHeaders: [first]
        )
        #expect(state.selectedHeader == first)

        var invalidations = 0
        withObservationTracking {
            _ = state.selectedHeader
        } onChange: {
            invalidations += 1
        }
        // Appending a second page keeps the selected header equal, so observers
        // (reader pane, toolbar, AI Sidebar) must not invalidate.
        state.currentFolderHeaders = [first, second]
        #expect(invalidations == 0)
        #expect(state.selectedHeader == first)

        // Updating the selected message's own metadata DOES notify observers.
        var edited = first
        edited.isRead.toggle()
        state.currentFolderHeaders = [edited, second]
        #expect(invalidations == 1)
        #expect(state.selectedHeader == edited)
    }

    @Test("the sender inspector observes selection presence only when the reader opens or closes")
    func inspectorSelectionPresence() {
        let state = MailNavigationState(selectedMessageID: "first")
        var invalidations = 0
        withObservationTracking {
            #expect(state.hasSelectedMessage)
        } onChange: { invalidations += 1 }
        state.selectedMessageID = "second"
        #expect(invalidations == 0)
        state.selectedMessageID = nil
        #expect(invalidations == 1)
        #expect(!state.hasSelectedMessage)
        state.selectedMessageID = "third"
        #expect(state.hasSelectedMessage)
    }

    @Test("hasActiveSearch only invalidates on empty-to-non-empty query transitions")
    func hasActiveSearchIgnoresMidQueryKeystrokes() {
        let state = MailNavigationState()
        #expect(!state.hasActiveSearch)

        state.searchText = "a"
        #expect(state.hasActiveSearch)

        var invalidations = 0
        withObservationTracking {
            _ = state.hasActiveSearch
        } onChange: {
            invalidations += 1
        }
        state.searchText = "ab"
        state.searchText = "abc"
        #expect(invalidations == 0)

        state.searchText = "   "
        #expect(invalidations == 1)
        #expect(!state.hasActiveSearch)
    }

    @Test("selecting next header advances within the loaded folder")
    func selectNextHeaderAdvancesWithinLoadedFolder() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let third = Self.makeHeader(id: "third")
        let state = MailNavigationState(
            selectedMessageID: first.id,
            currentFolderHeaders: [first, second, third]
        )

        state.selectNextHeader()

        #expect(state.selectedMessageID == second.id)
    }

    @Test("selecting previous header moves backward within the loaded folder")
    func selectPreviousHeaderMovesBackwardWithinLoadedFolder() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let third = Self.makeHeader(id: "third")
        let state = MailNavigationState(
            selectedMessageID: third.id,
            currentFolderHeaders: [first, second, third]
        )

        state.selectPreviousHeader()

        #expect(state.selectedMessageID == second.id)
    }

    @Test("adjacent selection stays put at list boundaries")
    func adjacentSelectionStaysPutAtListBoundaries() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let state = MailNavigationState(
            selectedMessageID: first.id,
            currentFolderHeaders: [first, second]
        )

        let before = state.readerSelectionRevision
        state.selectPreviousHeader()
        #expect(state.selectedMessageID == first.id)
        #expect(state.readerSelectionRevision == before)

        state.selectedMessageID = second.id
        state.selectNextHeader()
        #expect(state.selectedMessageID == second.id)
    }

    @Test("adjacent selection chooses the first header when nothing is selected")
    func adjacentSelectionChoosesFirstHeaderWhenNothingIsSelected() {
        let first = Self.makeHeader(id: "first")
        let second = Self.makeHeader(id: "second")
        let state = MailNavigationState(
            selectedMessageID: nil,
            currentFolderHeaders: [first, second]
        )

        state.selectNextHeader()
        #expect(state.selectedMessageID == first.id)

        state.selectedMessageID = nil
        state.selectPreviousHeader()
        #expect(state.selectedMessageID == first.id)
    }

    @Test("presentNewMessage clears reply and forward state")
    func presentNewMessageClearsComposeContext() {
        let replyHeader = Self.makeHeader(id: "reply")
        let forwardHeader = Self.makeHeader(id: "forward")
        let state = MailNavigationState()
        state.composeReplyTo = replyHeader
        state.composeForwardOf = forwardHeader

        state.presentNewMessage()

        #expect(state.presentedSheet == .compose)
        #expect(state.composePresentationID == 1)
        #expect(state.composeReplyTo == nil)
        #expect(state.composeForwardOf == nil)
    }

    @Test("compose presentations do not replace an active sheet")
    func composePresentationsDoNotReplaceActiveSheet() {
        let replyHeader = Self.makeHeader(id: "reply")
        let state = MailNavigationState(presentedSheet: .themePicker)
        state.composeForwardOf = Self.makeHeader(id: "stale-forward")

        state.presentReply(to: replyHeader)

        #expect(state.presentedSheet == .themePicker)
        #expect(state.composePresentationID == 0)
        #expect(state.composeReplyTo == nil)
        #expect(state.composeForwardOf?.id == "stale-forward")
    }

    @Test("select flagged smart view clears folder and message context")
    func selectFlaggedSmartViewClearsFolderAndMessageContext() {
        let state = MailNavigationState(
            selectedSourceID: MailSourceID(accountID: "account-a", mailboxID: "mailbox-a"),
            selectedFolderID: "inbox",
            selectedMessageID: "message-1",
            currentFolderHeaders: [Self.makeHeader(id: "message-1")]
        )
        state.bulkSelection = ["message-1"]

        state.selectFlaggedSmartView()

        #expect(state.isFlaggedSmartViewSelected)
        #expect(state.selectedSourceID == nil)
        #expect(state.selectedFolderID == MailNavigationState.flaggedSmartViewFolderID)
        #expect(state.selectedMessageID == nil)
        #expect(state.currentFolderHeaders.isEmpty)
        #expect(state.bulkSelection.isEmpty)
    }

    @Test("selecting snoozed and done smart views clears folder and message context")
    func selectingWorkflowSmartViewsClearsFolderAndMessageContext() {
        let state = MailNavigationState(
            selectedSourceID: MailSourceID(accountID: "account-a", mailboxID: "mailbox-a"),
            selectedFolderID: "inbox",
            selectedMessageID: "message-1",
            currentFolderHeaders: [Self.makeHeader(id: "message-1")],
            bulkSelection: ["message-1"]
        )

        state.selectSnoozedSmartView()

        #expect(state.isSnoozedSmartViewSelected)
        #expect(state.isSmartViewSelected)
        #expect(state.selectedSourceID == nil)
        #expect(state.selectedFolderID == MailNavigationState.snoozedSmartViewFolderID)
        #expect(state.selectedMessageID == nil)
        #expect(state.currentFolderHeaders.isEmpty)
        #expect(state.bulkSelection.isEmpty)

        state.selectedSourceID = MailSourceID(accountID: "account-a", mailboxID: "mailbox-a")
        state.selectedFolderID = "inbox"
        state.selectedMessageID = "message-2"
        state.currentFolderHeaders = [Self.makeHeader(id: "message-2")]
        state.bulkSelection = ["message-2"]

        state.selectDoneSmartView()

        #expect(state.isDoneSmartViewSelected)
        #expect(state.isSmartViewSelected)
        #expect(state.selectedSourceID == nil)
        #expect(state.selectedFolderID == MailNavigationState.doneSmartViewFolderID)
        #expect(state.selectedMessageID == nil)
        #expect(state.currentFolderHeaders.isEmpty)
        #expect(state.bulkSelection.isEmpty)
    }

    @Test("move sheet carries source and current folder context")
    func moveSheetCarriesSourceAndCurrentFolderContext() {
        let sourceID = MailSourceID(accountID: "account-a", mailboxID: "mailbox-a")
        let state = MailNavigationState()

        state.presentedSheet = .moveTo(
            messageIDs: ["message-1"],
            sourceID: sourceID,
            currentFolderID: "inbox"
        )

        #expect(state.presentedSheet == .moveTo(
            messageIDs: ["message-1"],
            sourceID: sourceID,
            currentFolderID: "inbox"
        ))
    }

    @Test("copy sheet carries source and current folder context")
    func copySheetCarriesSourceAndCurrentFolderContext() {
        let sourceID = MailSourceID(accountID: "account-a", mailboxID: "mailbox-a")
        let state = MailNavigationState()

        state.presentedSheet = .copyTo(
            messageIDs: ["message-1"],
            sourceID: sourceID,
            currentFolderID: "inbox"
        )

        #expect(state.presentedSheet == .copyTo(
            messageIDs: ["message-1"],
            sourceID: sourceID,
            currentFolderID: "inbox"
        ))
    }

    @Test("presentReply opens compose with only reply context")
    func presentReplySetsReplyContext() {
        let replyHeader = Self.makeHeader(id: "reply")
        let staleForwardHeader = Self.makeHeader(id: "forward")
        let sourceID = MailSourceID(accountID: "account-1", mailboxID: "mailbox-1")
        let state = MailNavigationState()
        state.composeForwardOf = staleForwardHeader
        state.composePrefill = ComposePrefill(bodyText: "Shared")

        state.presentReply(to: replyHeader, sourceID: sourceID)

        #expect(state.presentedSheet == .compose)
        #expect(state.composePresentationID == 1)
        #expect(state.composeReplyTo == replyHeader)
        #expect(state.composeForwardOf == nil)
        #expect(state.composePrefill == nil)
        #expect(state.composeSourceID == sourceID)
    }

    @Test("presentReplyAll opens compose with reply-all context")
    func presentReplyAllSetsReplyAllContext() {
        let replyHeader = Self.makeHeader(id: "reply-all")
        let staleForwardHeader = Self.makeHeader(id: "forward")
        let sourceID = MailSourceID(accountID: "account-1", mailboxID: "mailbox-1")
        let state = MailNavigationState()
        state.composeForwardOf = staleForwardHeader

        state.presentReplyAll(to: replyHeader, sourceID: sourceID)

        #expect(state.presentedSheet == .compose)
        #expect(state.composePresentationID == 1)
        #expect(state.composeReplyTo == replyHeader)
        #expect(state.composeReplyMode == .all)
        #expect(state.composeForwardOf == nil)
        #expect(state.composeSourceID == sourceID)
    }

    @Test("presentForward opens compose with only forward context")
    func presentForwardSetsForwardContext() {
        let forwardHeader = Self.makeHeader(id: "forward")
        let staleReplyHeader = Self.makeHeader(id: "reply")
        let sourceID = MailSourceID(accountID: "account-1", mailboxID: "mailbox-1")
        let state = MailNavigationState()
        state.composeReplyTo = staleReplyHeader
        state.composePrefill = ComposePrefill(bodyText: "Shared")

        state.presentForward(of: forwardHeader, sourceID: sourceID)

        #expect(state.presentedSheet == .compose)
        #expect(state.composePresentationID == 1)
        #expect(state.composeReplyTo == nil)
        #expect(state.composeReplyMode == .sender)
        #expect(state.composeForwardOf == forwardHeader)
        #expect(state.composePrefill == nil)
        #expect(state.composeSourceID == sourceID)
    }

    @Test("presentNewMessage with prefill opens compose with shared context")
    func presentNewMessageWithPrefillSetsSharedContext() {
        let state = MailNavigationState()
        let prefill = ComposePrefill(subject: "Shared", bodyText: "Shared body")

        state.presentNewMessage(prefill: prefill)

        #expect(state.presentedSheet == .compose)
        #expect(state.composePresentationID == 1)
        #expect(state.composeReplyTo == nil)
        #expect(state.composeForwardOf == nil)
        #expect(state.composePrefill == prefill)
    }

    @Test("compose presentation id increments for repeated compose presentations")
    func composePresentationIDIncrementsForSequentialComposePresentations() {
        let state = MailNavigationState()

        state.presentNewMessage()
        state.presentedSheet = nil
        state.presentNewMessage()

        #expect(state.composePresentationID == 2)
    }

    @Test("compose presentation id does not increment while compose is already active")
    func composePresentationIDDoesNotIncrementWhileComposeIsAlreadyActive() {
        let state = MailNavigationState()

        state.presentNewMessage()
        state.presentNewMessage()

        #expect(state.presentedSheet == .compose)
        #expect(state.composePresentationID == 1)
    }

    @Test("replaying a reader's mark-read event keeps folder storage and selection intact")
    func repeatedReadMutation() {
        let state = MailNavigationState(selectedMessageID: "a", currentFolderHeaders: [
            Self.makeHeader(id: "a"), Self.makeHeader(id: "b")
        ])
        state.updateHeader(id: "a") { $0.isRead = true }
        let read = state.currentFolderHeaders
        state.updateHeaders(ids: ["a", "missing"]) { $0.isRead = true }
        #expect(state.currentFolderHeaders.sharesRetainedBuffer(with: read))
        #expect(state.selectedHeader?.isRead == true)
        let replay = MessageListHeaderMutation.updating(read, ids: ["a"]) { $0.isRead = true }
        #expect(replay.sharesRetainedBuffer(with: read))
        state.updateHeaders(ids: ["a", "b"]) { $0.isFlagged = true }
        #expect(state.currentFolderHeaders.map(\.isFlagged) == [true, true])
        #expect(!read[0].isFlagged)
    }

    @Test("selectedHeader follows replacements, in-place edits and duplicate IDs")
    func selectedHeaderStaysCurrent() {
        let state = MailNavigationState()
        let first = Self.makeHeader(id: "a")
        var duplicate = Self.makeHeader(id: "a")
        duplicate.isFlagged = true
        state.currentFolderHeaders = [Self.makeHeader(id: "x"), first, duplicate]
        state.selectedMessageID = "a"
        #expect(state.selectedHeader?.isFlagged == false)

        state.updateHeader(id: "a") { $0.isRead = true }
        #expect(state.selectedHeader?.isRead == true)

        state.updateHeaders(ids: ["x", "a", "missing"]) { $0.isRead = true }
        #expect(state.currentFolderHeaders.map(\.isRead) == [true, true, duplicate.isRead])
        state.updateHeader(id: "a") { $0 = Self.makeHeader(id: "renamed") }
        #expect(state.selectedHeader?.isFlagged == true)
        state.selectedMessageID = "renamed"
        #expect(state.selectedHeader?.id == "renamed")

        state.currentFolderHeaders = [Self.makeHeader(id: "b")]
        #expect(state.selectedHeader == nil)
        state.selectedMessageID = "b"
        #expect(state.selectedHeader?.id == "b")

        state.currentFolderHeaders[0].isFlagged = true
        #expect(state.selectedHeader?.isFlagged == true)
    }

    private static func makeHeader(id: MessageHeader.ID, threadID: String? = nil) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: threadID ?? "thread-\(id)",
            folderID: "inbox",
            from: Correspondent(name: "Ada Lovelace", email: "ada@example.com"),
            to: [Correspondent(name: "Brev", email: "hello@brev.test")],
            subject: "Subject \(id)",
            snippet: "Snippet",
            date: Date(timeIntervalSince1970: 1_735_689_600)
        )
    }
}
