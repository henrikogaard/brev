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

import BrevCalendar
@testable import BrevSettings
import Foundation
import Testing

@Suite("PIMSourceRowPresentation")
struct PIMSourceRowPresentationTests {
    @Test("source toggle titles remain explicit and localized")
    func sourceToggleTitlesRemainExplicitAndLocalized() {
        #expect(PIMSourceRowPresentation.syncToggleTitle == "Background sync")
        #expect(PIMSourceRowPresentation.editingToggleTitle == "Allow editing")
    }

    @Test("the removal dialog states how many unsynced changes are lost")
    func removalCountsUnsyncedChanges() {
        let source = Self.source(status: .ready)
        let message = { PIMSourceRemovalPresentation.message(for: source, unsyncedChangeCount: $0) }

        #expect(message(0).contains("Work DAV"))
        #expect(!message(0).contains("unsynced"))
        #expect(message(1) == message(0) + " 1 unsynced change will be lost.")
        #expect(message(4) == message(0) + " 4 unsynced changes will be lost.")
    }

    private static func source(
        status: PIMSourceStatus,
        provider: PIMSourceProvider = .calDAV,
        kind: PIMSourceKind = .calendar,
        syncEnabled: Bool = false
    ) -> PIMSource {
        PIMSource(
            id: "src",
            kind: kind,
            provider: provider,
            displayName: "Work DAV",
            syncEnabled: syncEnabled,
            status: status,
            statusDetail: status == .failed ? "PROPFIND timed out" : nil
        )
    }

    @Test("provider and kind names compose the subtitle")
    func subtitleComposesProviderAndKind() {
        let cal = PIMSourceRowPresentation(
            source: Self.source(status: .ready, provider: .calDAV, kind: .calendar)
        )
        #expect(cal.subtitle == "CalDAV · Calendar")

        let card = PIMSourceRowPresentation(
            source: Self.source(status: .ready, provider: .cardDAV, kind: .contacts)
        )
        #expect(card.subtitle == "CardDAV · Contacts")

        let google = PIMSourceRowPresentation(
            source: Self.source(status: .ready, provider: .google, kind: .contacts)
        )
        #expect(google.subtitle == "Google · Contacts")
    }

    @Test("collection list heading names the source kind")
    func collectionsTitleNamesKind() {
        let titles = [PIMSourceKind.calendar, .contacts, .tasks].map {
            PIMSourceRowPresentation(source: Self.source(status: .ready, kind: $0)).collectionsTitle
        }
        #expect(titles == ["Calendars", "Contact groups", "Task lists"])
    }

    @Test("connected states allow sync toggling and disconnect")
    func connectedStatesAllowSyncAndDisconnect() {
        for status: PIMSourceStatus in [.ready, .syncing, .permissionLimited] {
            let row = PIMSourceRowPresentation(source: Self.source(status: status))
            #expect(row.canToggleSync, "expected sync toggle for (status)")
            #expect(row.canDisconnect, "expected disconnect for (status)")
        }
    }

    @Test("a failed first sync can still be paused")
    func failedSyncCanBePaused() {
        let row = PIMSourceRowPresentation(source: Self.source(status: .failed, syncEnabled: true))
        #expect(row.canToggleSync)
    }

    @Test("unconnected states cannot toggle sync")
    func unconnectedStatesCannotToggleSync() {
        for status: PIMSourceStatus in [.disconnected, .connecting, .authenticationRequired, .failed] {
            let row = PIMSourceRowPresentation(source: Self.source(status: status))
            #expect(!row.canToggleSync, "unexpected sync toggle for (status)")
            #expect(!row.canDisconnect, "unexpected disconnect for (status)")
        }
    }

    @Test("reconnect is offered for states with a credential remedy")
    func reconnectOfferedForCredentialRemedy() {
        for status: PIMSourceStatus in [.disconnected, .authenticationRequired, .failed] {
            let row = PIMSourceRowPresentation(source: Self.source(status: status))
            #expect(row.canReconnect, "expected reconnect for (status)")
        }
        let ready = PIMSourceRowPresentation(source: Self.source(status: .ready))
        #expect(!ready.canReconnect)
    }

    @Test("removal is blocked only while a connect is in flight")
    func removalBlockedOnlyWhileConnecting() {
        let connecting = PIMSourceRowPresentation(source: Self.source(status: .connecting))
        #expect(!connecting.canRemove)

        for status: PIMSourceStatus in PIMSourceStatus.allCases where status != .connecting {
            let row = PIMSourceRowPresentation(source: Self.source(status: status))
            #expect(row.canRemove, "expected remove for (status)")
        }
    }

    @Test("failed sources surface the diagnostic detail")
    func failedSourcesSurfaceDetail() {
        let row = PIMSourceRowPresentation(source: Self.source(status: .failed))
        #expect(row.statusDetail == "PROPFIND timed out")

        let ready = PIMSourceRowPresentation(source: Self.source(status: .ready))
        #expect(ready.statusDetail == nil)
    }

    @Test("status presentation comes from the shared presenter")
    func statusPresentationMatchesSharedPresenter() {
        for status: PIMSourceStatus in PIMSourceStatus.allCases {
            let row = PIMSourceRowPresentation(source: Self.source(status: status))
            let shared = PIMSourceStatusPresenter.presentation(for: status)
            #expect(row.statusTitle == shared.title)
            #expect(row.statusSymbolName == shared.symbolName)
        }
    }
}
