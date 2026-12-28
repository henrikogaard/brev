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
import BrevCalendar
@testable import BrevSettings
import Foundation
import Testing

@Suite("Calendar, contacts and tasks in Settings")
struct PIMServicePresentationTests {
    private static func source(
        _ status: PIMSourceStatus = .ready, id: String = "src", kind: PIMSourceKind = .calendar,
        account: String? = nil, syncEnabled: Bool = false
    ) -> PIMSource {
        PIMSource(
            id: id, kind: kind, provider: .calDAV, linkedAccountID: account, displayName: "Work DAV",
            syncEnabled: syncEnabled, status: status, statusDetail: status == .failed ? "PROPFIND timed out" : nil
        )
    }

    private static func presentation(_ status: PIMSourceStatus, syncEnabled: Bool = false) -> PIMServicePresentation {
        PIMServicePresentation(source: source(status, syncEnabled: syncEnabled))
    }

    // MARK: - What a service can do

    @Test("a working service is on or paused")
    func state() {
        #expect(Self.presentation(.ready, syncEnabled: true).state != Self.presentation(.ready).state)
        #expect(Self.presentation(.ready).state == "Paused")
        for status in PIMSourceStatus.allCases where status != .ready {
            #expect(Self.presentation(status).state == PIMSourceStatusPresenter.presentation(for: status).title)
        }
    }

    @Test(
        "only a connected service can be paused and synced, also when its last sync failed",
        arguments: PIMSourceStatus.allCases
    )
    func syncing(status: PIMSourceStatus) {
        let isConnected = [.ready, .syncing, .permissionLimited].contains(status)
        #expect(Self.presentation(status).canToggleSync == isConnected)
        #expect(Self.presentation(status).canSyncNow == (isConnected || status == .failed))
        #expect(Self.presentation(status, syncEnabled: true).canToggleSync == (isConnected || status == .failed))
    }

    @Test("signing in again is offered where it helps", arguments: PIMSourceStatus.allCases)
    func signingIn(status: PIMSourceStatus) {
        let helps: [PIMSourceStatus] = [.disconnected, .authenticationRequired, .failed]
        #expect(Self.presentation(status).canSignInAgain == helps.contains(status))
        #expect(Self.presentation(status).canRemove == (status != .connecting))
    }

    @Test("a failed service says what went wrong")
    func detail() {
        #expect(Self.presentation(.failed).detail == "PROPFIND timed out")
        #expect(Self.presentation(.ready).detail == nil)
    }

    @Test("the question before removing says how many unsynced changes are lost")
    func removalCountsUnsyncedChanges() {
        let message = { PIMSourceRemovalPresentation.message(for: Self.source(), unsyncedChangeCount: $0) }
        #expect(message(0).contains("Work DAV"))
        #expect(message(4).hasPrefix(message(0)) && message(4) != message(0))
        #expect(message(1) != message(4))
    }

    // MARK: - The rows on an account

    private static func account(_ id: String, _ backend: String) -> BrevAccount {
        BrevAccount(
            id: id,
            displayName: id,
            emailAddress: "robin@example.org",
            backendIdentifier: backend,
            backendDisplayName: id
        )
    }

    private static func items(_ account: BrevAccount, _ sources: [PIMSource] = [],
                              canConnectGoogle: Bool = true) -> [AccountServiceItem] {
        AccountServiceItem.items(
            for: account, sources: sources, supportedKinds: [.calendar, .contacts, .tasks], canConnectGoogle: canConnectGoogle
        )
    }

    @Test("a Gmail account connects through Google, others through their own server")
    func connections() {
        let gmail = Self.account("g", BrevAccount.gmailAPIBackendIdentifier)
        #expect(Self.items(gmail).map(\.kind) == [.calendar, .contacts, .tasks])
        #expect(Self.items(gmail).allSatisfy { $0.connection == .google })
        let server = Self.account("s", BrevAccount.imapSMTPBackendIdentifier)
        #expect(Self.items(server).allSatisfy { $0.connection == .server })
    }

    @Test("a connected service keeps its row and no longer offers to connect")
    func connected() {
        let gmail = Self.account("g", BrevAccount.gmailAPIBackendIdentifier)
        let items = Self.items(gmail, [Self.source(id: "cal", account: "g")])
        #expect(items.map(\.id) == Self.items(gmail).map(\.id))
        #expect(items[0].source?.id == "cal" && items[0].connection == nil)
        #expect(items[1].source == nil && items[1].connection == .google)
        // Without a way to connect Google, only what is there already.
        #expect(Self.items(gmail, [Self.source(id: "cal", account: "g")], canConnectGoogle: false).map(\.kind) == [.calendar])
    }

    @Test("a server that belongs to no account in the list has its own place")
    func otherSources() {
        let account = Self.account("s", BrevAccount.imapSMTPBackendIdentifier)
        let sources = [Self.source(id: "own"), Self.source(id: "mine", account: "s"), Self.source(id: "gone", account: "old")]
        #expect(AccountServiceItem.otherSources(sources, accounts: [account]).map(\.id) == ["own", "gone"])
    }
}
