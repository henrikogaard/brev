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

#if os(macOS)
import AppKit
#endif
import BrevBackend
import BrevCalendar
@testable import BrevMail
import BrevThemes
import Combine
import Foundation
import Observation
import SwiftUI
import Testing

@Suite("Reader and context selection-step invalidation")
@MainActor
struct ReaderContextInvalidationTests {
    @Test("stepping between messages with matching flags does not notify unchanged navigation observables")
    func navigationStepDoesNotFireUnchangedObservables() {
        let headerA = Self.header(id: "a", threadID: "t-a", isRead: true, isFlagged: false)
        let headerB = Self.header(id: "b", threadID: "t-b", isRead: true, isFlagged: false)
        let headerC = Self.header(id: "c", threadID: "t-c", isRead: false, isFlagged: true)
        let navigation = MailNavigationState(
            selectedFolderID: "inbox",
            selectedMessageID: "a",
            currentFolderHeaders: [headerA, headerB, headerC]
        )

        var notified: Set<String> = []
        withObservationTracking { _ = navigation.isFindingInMessage } onChange: { notified.insert("isFindingInMessage") }
        withObservationTracking { _ = navigation.isReadingFocused } onChange: { notified.insert("isReadingFocused") }
        withObservationTracking { _ = navigation.hasSelectedMessage } onChange: { notified.insert("hasSelectedMessage") }
        withObservationTracking { _ = navigation.hasSelectedHeader } onChange: { notified.insert("hasSelectedHeader") }
        withObservationTracking { _ = navigation.selectedHeaderCommandSummary } onChange: {
            notified.insert("selectedHeaderCommandSummary")
        }
        withObservationTracking { _ = navigation.isSelecting } onChange: { notified.insert("isSelecting") }
        withObservationTracking { _ = navigation.bulkSelection } onChange: { notified.insert("bulkSelection") }

        navigation.selectKeyboardRow("b")
        navigation.endSelection()

        #expect(notified.isEmpty)
        #expect(navigation.selectedHeader?.id == "b")
        #expect(navigation.selectedThreadHeaders.map(\.id) == ["b"])

        // Stepping onto an unread flagged message DOES update the command summary.
        var summaryNotified = false
        withObservationTracking { _ = navigation.selectedHeaderCommandSummary } onChange: {
            summaryNotified = true
        }
        navigation.selectKeyboardRow("c")
        #expect(summaryNotified)
        #expect(navigation.selectedHeaderCommandSummary == .init(folderID: "inbox", isRead: false, isFlagged: true))
    }

    @Test("unrelated header updates do not notify selectedThreadHeaders observers")
    func unrelatedHeaderUpdateKeepsSelectedThreadHeadersSilent() {
        let headerA = Self.header(id: "a", threadID: "t-a", isRead: true, isFlagged: false)
        let headerB = Self.header(id: "b", threadID: "t-b", isRead: false, isFlagged: false)
        let navigation = MailNavigationState(
            selectedFolderID: "inbox",
            selectedMessageID: "a",
            currentFolderHeaders: [headerA, headerB]
        )

        var threadNotified = false
        withObservationTracking { _ = navigation.selectedThreadHeaders } onChange: {
            threadNotified = true
        }
        navigation.updateHeader(id: "b") { $0.isRead = true }
        #expect(!threadNotified)

        navigation.updateHeader(id: "a") { $0.isFlagged = true }
        #expect(threadNotified)
        #expect(navigation.selectedThreadHeaders.first?.isFlagged == true)
    }

    @Test("RelatedConversationController idle anchor switches do not fire redundant observable notifications")
    func relatedConversationIdleAnchorUpdateDoesNotNotify() {
        let backend = MockBackend()
        let sourceID = MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
        let controller = RelatedConversationController()
        let headerA = Self.header(id: "a", threadID: "t-a")
        let headerB = Self.header(id: "b", threadID: "t-b")

        controller.updateAnchor(header: headerA, sourceID: sourceID, backend: backend)

        var notified: Set<String> = []
        withObservationTracking { _ = controller.snapshot } onChange: { notified.insert("snapshot") }
        withObservationTracking { _ = controller.isLoadingRemote } onChange: { notified.insert("isLoadingRemote") }
        withObservationTracking { _ = controller.remoteLoadDidFail } onChange: { notified.insert("remoteLoadDidFail") }
        withObservationTracking { _ = controller.remoteLoadAttempted } onChange: { notified.insert("remoteLoadAttempted") }
        withObservationTracking { _ = controller.includesSpamAndTrash } onChange: { notified.insert("includesSpamAndTrash") }
        withObservationTracking { _ = controller.canLoadRelated } onChange: { notified.insert("canLoadRelated") }

        controller.updateAnchor(header: headerB, sourceID: sourceID, backend: backend)

        #expect(notified.isEmpty)
    }

    @Test("MessageAttachmentController cancelActiveDownload stays silent when idle")
    func attachmentControllerCancelIsSilentWhenIdle() {
        let controller = MessageAttachmentController()
        var changeCount = 0
        let cancellable = controller.objectWillChange.sink { changeCount += 1 }
        defer { cancellable.cancel() }

        controller.cancelActiveDownload()

        #expect(changeCount == 0)
    }

    @Test("MailSenderContactActions does not flash resolving or repeat state changes when unavailable")
    func contactActionsUnavailableResolveDoesNotFlash() async {
        let actions = MailSenderContactActions()
        await actions.resolve(email: "first@example.com")
        #expect(actions.state == .unavailable)

        var stateChanged = false
        withObservationTracking { _ = actions.state } onChange: { stateChanged = true }
        await actions.resolve(email: "second@example.com")

        #expect(!stateChanged)
        #expect(actions.state == .unavailable)
    }

    private static func header(
        id: String,
        threadID: String,
        isRead: Bool = true,
        isFlagged: Bool = false
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: threadID,
            folderID: "inbox",
            from: Correspondent(name: "Sender \(id)", email: "\(id)@example.com"),
            subject: "Subject \(id)",
            snippet: "Snippet \(id)",
            date: Date(timeIntervalSince1970: 1_800_000_000),
            isRead: isRead,
            isFlagged: isFlagged
        )
    }
}

#if os(macOS)
@Suite("Reader and context hosted invalidation", .serialized)
@MainActor
struct ReaderContextHostedInvalidationTests {
    @Test("MailContextInspectorModifier keeps its wrapped content still on selection steps")
    func inspectorModifierKeepsWrappedContentStillOnSelectionStep() async {
        let headerA = Self.header(id: "a", email: "a@example.com")
        let headerB = Self.header(id: "b", email: "b@example.com")
        let navigation = MailNavigationState(
            selectedFolderID: "inbox",
            selectedMessageID: "a",
            currentFolderHeaders: [headerA, headerB]
        )
        let log = RenderCounterLog()
        let host = HostedView(InspectorModifierProbe(navigation: navigation, log: log))
        defer { host.close() }
        await host.settle()

        log.reset()
        navigation.selectKeyboardRow("b")
        await host.settle()

        #expect(log.outerBodies == 0)
        #expect(log.wrappedBodies == 0)
    }

    @Test("PeopleUpdatesObserverModifier stays silent on selection steps when inactive")
    func peopleUpdatesObserverStaysSilentWhenInactive() async {
        let headerA = Self.header(id: "a", email: "a@example.com")
        let headerB = Self.header(id: "b", email: "b@example.com")
        let navigation = MailNavigationState(
            selectedFolderID: "inbox",
            selectedMessageID: "a",
            currentFolderHeaders: [headerA, headerB]
        )
        let log = RenderCounterLog()
        var openedIDs: [String] = []
        let host = HostedView(
            PeopleUpdatesProbe(
                isActive: false,
                navigation: navigation,
                log: log,
                onOpened: { openedIDs.append($0) }
            )
        )
        defer { host.close() }
        await host.settle()

        log.reset()
        navigation.selectKeyboardRow("b")
        await host.settle()

        #expect(log.outerBodies == 0)
        #expect(openedIDs.isEmpty)
    }

    @Test("ReaderQuickReplyFooter keeps the quick-reply text field mounted across target switches")
    func quickReplyFooterPreservesBarIdentityAcrossTargetSwitches() async throws {
        let state = QuickReplySwitchState()
        let host = HostedView(QuickReplyFooterProbe(state: state))
        defer { host.close() }
        await host.settle()

        let initialField = try #require(host.firstTextField())
        state.targetID = "msg-2"
        state.recipientName = "Grace Hopper"
        await host.settle()

        let updatedField = try #require(host.firstTextField())
        #expect(initialField === updatedField)
    }

    @Test("SenderContextPanel keeps sender card mounted across pending, loading, and loaded transitions")
    func senderContextPanelPreservesCardAcrossPendingToLoaded() async throws {
        let headerA = Self.header(id: "a", email: "ada@example.com")
        let headerB = Self.header(id: "b", email: "grace@example.com")
        let snapshot = SenderContextSnapshot(
            identity: SenderContextIdentity(email: "ada@example.com", displayName: "Sender a", contactDisplayName: nil),
            messageCount: 2,
            firstSeen: Date(timeIntervalSince1970: 1_800_000_000),
            lastSeen: Date(timeIntervalSince1970: 1_800_000_000),
            recent: [
                SenderContextRecentItem(
                    id: "other",
                    folderID: "inbox",
                    subject: "Earlier",
                    date: Date(timeIntervalSince1970: 1_799_900_000),
                    folderName: "Inbox",
                    sourceID: nil
                ),
            ]
        )
        let contactStore = CountingContactStore()
        let contactActions = Self.makeContactActions(contactStore: contactStore)
        let state = SenderPanelSwitchState(state: .pending(headerA))
        let host = HostedView(SenderPanelSwitchProbe(model: state, contactActions: contactActions))
        defer { host.close() }
        await host.settle()

        #expect(await contactStore.lookupCalls == 1)

        // Transitioning through loading and loaded for the same sender must keep
        // the hoisted sender card mounted instead of re-running its contact task.
        state.state = .loading(headerA)
        await host.settle()
        #expect(await contactStore.lookupCalls == 1)

        state.state = .loaded(headerA, snapshot)
        await host.settle()
        #expect(await contactStore.lookupCalls == 1)

        // Switching to a different sender still triggers a fresh contact lookup.
        state.state = .pending(headerB)
        await host.settle()
        #expect(await contactStore.lookupCalls == 2)
    }

    private static func makeContactActions(contactStore: CountingContactStore) -> MailSenderContactActions {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let source = PIMSource(
            id: "contacts-1",
            kind: .contacts,
            provider: .google,
            displayName: "Contacts",
            enabledCapabilities: [.read],
            status: .ready,
            createdAt: now,
            updatedAt: now
        )
        let coordinator = PIMSourceCoordinator(
            store: SingleContactsSourceStore(source: source),
            credentials: EmptyCredentialStore(),
            localData: EmptyLocalDataStore(),
            now: { now }
        )
        let collectionStore = EmptyCollectionStore()
        let syncService = PIMContactSyncService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            contactStore: contactStore,
            cursorStore: EmptyCursorStore(),
            credentials: EmptyCredentialStore(),
            now: { now }
        )
        return MailSenderContactActions(
            coordinator: coordinator,
            contactSyncService: syncService
        )
    }

    private static func header(id: String, email: String) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: "t-\(id)",
            folderID: "inbox",
            from: Correspondent(name: "Sender \(id)", email: email),
            subject: "Subject \(id)",
            snippet: "Snippet",
            date: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }
}

@MainActor
private final class RenderCounterLog {
    var outerBodies = 0
    var wrappedBodies = 0

    func reset() {
        outerBodies = 0
        wrappedBodies = 0
    }
}

private struct InspectorModifierProbe: View {
    let navigation: MailNavigationState
    let log: RenderCounterLog
    @State private var isPresented = true
    @State private var selectedTab = MailContextColumnTab.sender

    var body: some View {
        log.outerBodies += 1
        return WrappedContentProbe(log: log)
            .modifier(MailContextInspectorModifier(
                isPresented: $isPresented,
                selectedTab: $selectedTab,
                onToggle: {},
                platform: .macOS,
                selectedHeader: { navigation.selectedHeader },
                sourceID: nil,
                backend: nil,
                aiBackend: nil,
                actionFolders: [],
                focusedFolder: nil,
                actionSourceScope: .currentMailbox,
                executeAction: nil,
                folderNameByID: [:],
                composeActions: MailComposePresentationActions(
                    newMessage: {},
                    reply: { _ in },
                    replyAll: { _ in },
                    forward: { _ in }
                ),
                onOpenMessage: { _ in },
                onShowAllFromSender: { _ in }
            ))
            .brevTheme(.brevPaper)
    }
}

private struct WrappedContentProbe: View {
    let log: RenderCounterLog

    var body: some View {
        log.wrappedBodies += 1
        return Text(verbatim: "Reader")
    }
}

private struct PeopleUpdatesProbe: View {
    let isActive: Bool
    let navigation: MailNavigationState
    let log: RenderCounterLog
    let onOpened: (String) -> Void

    var body: some View {
        log.outerBodies += 1
        return Text(verbatim: "List")
            .modifier(PeopleUpdatesObserverModifier(
                isActive: isActive,
                activeTab: .people,
                signalRefreshKey: "fixed",
                navigation: navigation,
                onOverridesChanged: {},
                onTabChanged: {},
                onMessageOpened: onOpened,
                onRefreshSignals: {}
            ))
    }
}

@Observable
@MainActor
private final class QuickReplySwitchState {
    var targetID = "msg-1"
    var recipientName = "Ada Lovelace"
    var draft = ""
}

private struct QuickReplyFooterProbe: View {
    @Bindable var state: QuickReplySwitchState

    var body: some View {
        ReaderQuickReplyFooter(
            targetID: state.targetID,
            bar: ReaderQuickReplyBar(
                targetID: state.targetID,
                recipientName: state.recipientName,
                onSend: { _ in true },
                onExpand: { _ in },
                isDisabled: false,
                draft: $state.draft
            )
        )
        .brevTheme(.brevPaper)
    }
}

@Observable
@MainActor
private final class SenderPanelSwitchState {
    var state: SenderContextPanelState

    init(state: SenderContextPanelState) {
        self.state = state
    }
}

private struct SenderPanelSwitchProbe: View {
    @Bindable var model: SenderPanelSwitchState
    let contactActions: MailSenderContactActions

    var body: some View {
        SenderContextPanel(
            state: model.state,
            sourceID: nil,
            composeActions: MailComposePresentationActions(
                newMessage: {},
                reply: { _ in },
                replyAll: { _ in },
                forward: { _ in }
            ),
            onOpenMessage: { _ in },
            onShowAllFromSender: { _ in },
            contactActions: contactActions,
            onOpenCalendar: {},
            onOpenContacts: {}
        )
        .frame(width: 320, height: 420)
        .brevTheme(.brevPaper)
    }
}

private actor SingleContactsSourceStore: PIMSourceStore {
    let source: PIMSource

    init(source: PIMSource) {
        self.source = source
    }

    func allSources() async throws -> [PIMSource] { [source] }
    func save(_: PIMSource) async throws {}
    func deleteSource(id _: PIMSource.ID) async throws {}
}

private actor EmptyCredentialStore: CalDAVCredentialStore {
    func credential(for _: String) async throws -> CalDAVCredential? { nil }
    func setCredential(_: CalDAVCredential, for _: String) async throws {}
    func deleteCredential(for _: String) async throws {}
}

private actor EmptyLocalDataStore: PIMSourceLocalDataStore {
    func deleteSyncAndDraftData(for _: PIMSource.ID) async throws {}
    func deleteCachedContent(for _: PIMSource.ID) async throws {}
    func markCacheDisconnected(for _: PIMSource.ID) async throws {}
}

private actor EmptyCollectionStore: PIMCollectionStore {
    func collections(for _: PIMSource.ID) async throws -> [PIMCollection] { [] }
    func saveCollections(_: [PIMCollection], for _: PIMSource.ID) async throws {}
    func deleteCollections(for _: PIMSource.ID) async throws {}
}

private actor CountingContactStore: PIMContactStore {
    private(set) var lookupCalls = 0

    func contacts(for _: PIMSource.ID) async throws -> [PIMContact] {
        lookupCalls += 1
        return []
    }

    func saveContacts(_: [PIMContact], for _: PIMSource.ID) async throws {}
    func deleteContacts(for _: PIMSource.ID) async throws {}
}

private actor EmptyCursorStore: PIMContactSyncCursorStore {
    func cursor(for _: PIMSource.ID, scope _: String) async throws -> PIMContactSyncCursor? { nil }
    func saveCursor(_: PIMContactSyncCursor, for _: PIMSource.ID) async throws {}
    func deleteCursor(for _: PIMSource.ID, scope _: String) async throws {}
}

@MainActor
private struct HostedView<Content: View> {
    private let window: NSWindow

    init(_ rootView: Content) {
        let host = NSHostingView(rootView: rootView)
        host.frame = CGRect(x: 0, y: 0, width: 640, height: 420)
        window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
    }

    func close() { window.close() }

    func firstTextField() -> NSTextField? {
        guard let root = window.contentView else { return nil }
        return Self.descendants(of: root).compactMap { $0 as? NSTextField }.first
    }

    private static func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    func settle() async {
        for _ in 0 ..< 10 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            await Task.yield()
        }
    }
}
#endif
