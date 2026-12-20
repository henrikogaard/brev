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

import BrevAI
import BrevBackend
@testable import BrevMail
import Foundation
import Testing

@Suite("Progressive mail search")
struct MailSearchProgressTests {
    let source = MailSourceID(accountID: "a", mailboxID: "a")
    let other = MailSourceID(accountID: "b", mailboxID: "b")

    @Test("unverified results remain retryable without reporting partial results")
    func unverifiedResultsRemainRetryableWithoutReportingPartialResults() {
        var state = MailSearchProgressState()
        let request = state.begin(sources: [source])
        state.apply(MailSearchUpdate(headers: [], coverage: .unverified), source: source, request: request)
        #expect(!state.hasPartialResults)
        #expect(!state.canRetry)
        state.apply(MailSearchUpdate(headers: [], coverage: .unverified, isComplete: true), source: source, request: request)
        #expect(!state.hasPartialResults)
        #expect(state.canRetry)
    }

    @Test("normal completion does not report partial results")
    func normalCompletionDoesNotReportPartialResults() {
        var state = MailSearchProgressState()
        let request = state.begin(sources: [source])
        state.apply(MailSearchUpdate(headers: [], coverage: .server, isComplete: true), source: source, request: request)
        #expect(!state.hasPartialResults)
        #expect(!state.canRetry)
    }

    @MainActor
    @Test("a new search worker cancels and replaces the previous request")
    func workerReplacementCancelsPrevious() async {
        let worker = MailSearchTaskOwner()
        let started = SearchWorkerSignal()
        var canceled = false
        var completed = false
        let first = Task {
            await worker.run {
                await started.signal()
                do {
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                } catch {
                    canceled = true
                }
            }
        }
        await started.wait()
        await worker.run { completed = true }
        await first.value
        #expect(canceled)
        #expect(completed)
    }

    @Test("retry waits until other mailbox searches settle")
    func retryWaitsForOtherSources() {
        var state = MailSearchProgressState()
        let request = state.begin(sources: [source, other])
        state.fail(source: source, request: request)
        #expect(!state.hasPartialResults)
        #expect(!state.canRetry)
        state.apply(MailSearchUpdate(headers: [], coverage: .server, isComplete: true), source: other, request: request)
        #expect(state.hasPartialResults)
        #expect(state.canRetry)
    }

    @Test("attachment match names merge per source and reset on replacement")
    func attachmentMatchNames() {
        var state = MailSearchProgressState()
        let request = state.begin(sources: [source])
        state.apply(
            MailSearchUpdate(
                headers: [header("hit", 1)],
                coverage: .cached,
                attachmentMatchNames: ["hit": "invoice.pdf"]
            ),
            source: source,
            request: request
        )
        #expect(state.matchedAttachmentName(for: "hit", source: source) == "invoice.pdf")
        #expect(state.matchedAttachmentName(for: "hit", source: other) == nil)
        #expect(state.matchedAttachmentName(for: "miss", source: source) == nil)

        // A replacing update clears names carried by the previous page.
        state.apply(
            MailSearchUpdate(
                headers: [header("hit", 1)],
                coverage: .server,
                replacesResults: true
            ),
            source: source,
            request: request
        )
        #expect(state.matchedAttachmentName(for: "hit", source: source) == nil)
    }

    @Test("finishing an interrupted request settles progress without affecting newer requests")
    func interruptedRequestSettles() {
        var state = MailSearchProgressState()
        let old = state.begin(sources: [source])
        let current = state.begin(sources: [source])
        state.finish(request: old)
        #expect(state.isSearching)
        #expect(!state.hasFailure)
        state.finish(request: current)
        #expect(!state.isSearching)
        #expect(state.hasFailure)
    }

    @Test("server pages replace provisional cache and retain source-qualified duplicates")
    func serverPagesReplaceCache() {
        var state = MailSearchProgressState()
        let request = state.begin(sources: [source, other])
        let applied1 = state.apply(
            MailSearchUpdate(headers: [header("cached", 1)], coverage: .cached),
            source: source,
            request: request
        )
        #expect(applied1)
        let applied2 = state.apply(
            MailSearchUpdate(headers: [header("same", 3)], coverage: .server),
            source: source,
            request: request
        )
        #expect(applied2)
        let applied3 = state.apply(
            MailSearchUpdate(headers: [header("older", 2), header("same", 3)], coverage: .server),
            source: source,
            request: request
        )
        #expect(applied3)
        let applied4 = state.apply(
            MailSearchUpdate(headers: [header("same", 1)], coverage: .cached, isComplete: true),
            source: other,
            request: request
        )
        #expect(applied4)
        #expect(state.headers(for: source).map(\.id) == ["same", "older"])
        #expect(state.headers(for: other).map(\.id) == ["same"])
        #expect(state.cachedSourceCount == 1)
    }

    @MainActor
    @Test("coalesced arrivals and replacements keep source ordering and remove superseded rows")
    func unifiedProjection() throws {
        let sources = try [source, other].map { id in
            try #require(UnifiedInboxSearchSource(section: MailSourceSection(
                id: id, account: .preview,
                mailbox: .init(id: id.mailboxID, email: "team@example.org", displayName: "Team", isPrimary: true),
                folders: [Folder(id: "INBOX", name: "Inbox", role: .inbox)]
            )))
        }
        var state = MailSearchProgressState()
        let request = state.begin(sources: [source, other])
        let projection = UnifiedSearchProjection(sources: sources)
        func accept(_ update: MailSearchUpdate, at index: Int) throws {
            let changes = state.applyChanges(update, source: sources[index].sourceID, request: request)
            try projection.accept(#require(changes), from: sources[index])
        }
        try accept(MailSearchUpdate(headers: [header("keep", 2)], coverage: .cached), at: 1)
        try accept(MailSearchUpdate(headers: [header("remove", 3)], coverage: .cached), at: 0)
        #expect(projection.publish().map(\.header.id) == ["remove", "keep"])
        try accept(MailSearchUpdate(headers: [header("older", 1)], coverage: .cached), at: 0)
        try accept(MailSearchUpdate(headers: [header("a", 2)], coverage: .server), at: 0)
        try accept(MailSearchUpdate(headers: [header("b", 2)], coverage: .server), at: 0)
        #expect(projection.publish().map(\.header.id) == ["b", "a", "keep"])
        try accept(MailSearchUpdate(headers: [], coverage: .server, replacesResults: true), at: 0)
        #expect(projection.publish().map(\.header.id) == ["keep"])
    }

    @Test("stale progress cannot replace a newer query, including the same text repeated")
    func staleRequestIsIgnored() {
        var state = MailSearchProgressState()
        let old = state.begin(sources: [source])
        let current = state.begin(sources: [source])
        let applied5 = state.apply(
            MailSearchUpdate(headers: [header("stale", 2)], coverage: .server),
            source: source,
            request: old
        )
        #expect(!applied5)
        let applied6 = state.apply(
            MailSearchUpdate(headers: [header("new", 1)], coverage: .server, isComplete: true),
            source: source,
            request: current
        )
        #expect(applied6)
        #expect(state.headers(for: source).map(\.id) == ["new"])
        #expect(!state.isSearching)
        let late = state.apply(
            MailSearchUpdate(headers: [header("late", 3)], coverage: .server),
            source: source,
            request: current
        )
        #expect(!late)
    }

    @MainActor
    @Test("partial search pages preserve the open reader until final reconciliation")
    func partialPagesPreserveReader() {
        let selected = header("open", 3)
        let navigation = MailNavigationState(currentFolderHeaders: [selected, header("reply", 1, threadID: "open")])
        navigation.selectedMessageID = selected.id
        navigation.installPartialSearchHeaders([header("match", 2)])
        #expect(navigation.selectedMessageID == "open")
        #expect(navigation.currentFolderHeaders.map(\.id) == ["match", "open", "reply"])
    }

    @Test("failed sources keep partial results and cannot claim complete server coverage")
    func failureRetainsPartialResults() {
        var state = MailSearchProgressState()
        let request = state.begin(sources: [source])
        _ = state.apply(MailSearchUpdate(headers: [header("partial", 1)], coverage: .server), source: source, request: request)
        state.fail(source: source, request: request)
        #expect(state.hasFailure)
        #expect(!state.isSearching)
        #expect(state.headers(for: source).count == 1)
    }

    @Test("MailSearchExecution augments cached main-UI search with offline semantic recall while excluding Trash/Spam")
    func mainUISearchOfflineSemanticRecall() async throws {
        let account = BrevAccount(id: "acc-sem", displayName: "Henrik", emailAddress: "henrik@ogard.no")
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let trash = Folder(id: "trash", name: "Trash", role: .trash)
        let boardingPass = MessageHeader(
            id: "m-sas",
            threadID: "t-sas",
            folderID: "inbox",
            from: Correspondent(name: "SAS", email: "noreply@sas.no"),
            subject: "Boarding Pass SK402",
            snippet: "Oslo to London Seat 12A PNR X9K2L",
            date: Date(timeIntervalSince1970: 1000)
        )
        let deletedFlight = MessageHeader(
            id: "m-trash",
            threadID: "t-trash",
            folderID: "trash",
            from: Correspondent(name: "SAS", email: "noreply@sas.no"),
            subject: "Boarding Pass SK999",
            snippet: "Deleted booking Seat 1A",
            date: Date(timeIntervalSince1970: 2000)
        )
        let backend = MockBackend(
            account: account,
            folders: [inbox, trash],
            messagesByFolder: ["inbox": [boardingPass], "trash": [deletedFlight]]
        )
        let localIndex = LocalSemanticSearchIndex(enableNativeEmbeddings: false)
        var updates: [MailSearchUpdate] = []

        let results = try await MailSearchExecution.run(
            backend: backend,
            query: SearchQuery(text: "flight confirmation", execution: .cacheOnly),
            sourceID: nil,
            semanticIndex: localIndex,
            onUpdate: { update in
                updates.append(update)
            }
        )
        #expect(results.map(\.id) == ["m-sas"])
        #expect(!results.map(\.id).contains("m-trash"))
        #expect(updates.last?.headers.map(\.id) == ["m-sas"])

        // Structured metadata predicates (e.g. `from`) must be preserved during semantic recall.
        let filteredResults = try await MailSearchExecution.run(
            backend: backend,
            query: SearchQuery(text: "flight confirmation", from: "norwegian.com", execution: .cacheOnly),
            sourceID: nil,
            semanticIndex: localIndex,
            onUpdate: { _ in }
        )
        #expect(filteredResults.isEmpty)
    }

    @MainActor
    @Test("Gmail-shaped progressive cached search retains all pages when an empty completion update arrives")
    func gmailShapedProgressiveCachedSearchRetainsAllPages() async throws {
        let account = BrevAccount(id: "acc-gmail", displayName: "Henrik", emailAddress: "henrik@ogard.no")
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let trash = Folder(id: "TRASH", name: "Trash", role: .trash)
        let page1Hit = MessageHeader(
            id: "m-lex-1",
            threadID: "t-1",
            folderID: "INBOX",
            from: Correspondent(name: "Travel", email: "travel@example.org"),
            subject: "Flight confirmation Oslo",
            snippet: "Booking reference 111",
            date: Date(timeIntervalSince1970: 3000)
        )
        let page2Hit = MessageHeader(
            id: "m-lex-2",
            threadID: "t-2",
            folderID: "INBOX",
            from: Correspondent(name: "Travel", email: "travel@example.org"),
            subject: "Flight confirmation Bergen",
            snippet: "Booking reference 222",
            date: Date(timeIntervalSince1970: 2000)
        )
        let semanticHit = MessageHeader(
            id: "m-sem-sas",
            threadID: "t-3",
            folderID: "INBOX",
            from: Correspondent(name: "SAS", email: "noreply@sas.no"),
            subject: "Boarding Pass SK402",
            snippet: "Oslo to London Seat 12A PNR X9K2L",
            date: Date(timeIntervalSince1970: 1000)
        )
        let backend = ProgressiveSearchTestBackend(
            account: account,
            folders: [inbox, trash],
            cachedHeaders: [page1Hit, page2Hit, semanticHit],
            scriptedUpdates: [
                MailSearchUpdate(headers: [page1Hit], coverage: .cached, replacesResults: true, isComplete: false),
                MailSearchUpdate(headers: [page2Hit], coverage: .cached, replacesResults: false, isComplete: false),
                MailSearchUpdate(headers: [], coverage: .cached, replacesResults: false, isComplete: true)
            ],
            scriptedReturn: [page1Hit, page2Hit]
        )

        var state = MailSearchProgressState()
        let request = state.begin(sources: [source])
        let localIndex = LocalSemanticSearchIndex(enableNativeEmbeddings: false)
        let targetSource = source

        let results = try await MailSearchExecution.run(
            backend: backend,
            query: SearchQuery(text: "flight confirmation", execution: .cacheOnly),
            sourceID: nil,
            semanticIndex: localIndex,
            onUpdate: { update in
                await MainActor.run {
                    _ = state.apply(update, source: targetSource, request: request)
                }
            }
        )

        #expect(Set(results.map(\.id)) == ["m-lex-1", "m-lex-2", "m-sem-sas"])
        #expect(Set(state.headers(for: source).map(\.id)) == ["m-lex-1", "m-lex-2", "m-sem-sas"])
        #expect(!state.isSearching)
        #expect(state.cachedSourceCount == 1)
    }

    @MainActor
    @Test("whole-word server search keeps cached prefix matches in scope", arguments: [false, true])
    func cachedSenderPrefixSurvivesServerSearch(allMailboxes: Bool) async throws {
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let sent = Folder(id: "SENT", name: "Sent", role: .sent)
        let trash = Folder(id: "TRASH", name: "Trash", role: .trash)
        func message(_ id: String, in folder: Folder, name: String, email: String) -> MessageHeader {
            MessageHeader(id: id, threadID: id, folderID: folder.id, from: Correspondent(name: name, email: email),
                          subject: "Your new track", snippet: "", date: .distantPast)
        }
        let byName = message("name", in: inbox, name: "Suno", email: "music@example.org")
        let byEmail = message("email", in: inbox, name: "Studio", email: "suno@example.org")
        let bySubject = header("Sunday", 3)
        let sentHit = message("sent", in: sent, name: "Suno", email: "music@example.org")
        let trashed = message("trash", in: trash, name: "Suno", email: "music@example.org")
        let preview = [byName, byEmail, bySubject] + (allMailboxes ? [sentHit, trashed] : [])
        let server = allMailboxes ? [byEmail, header("server", 4)] : []
        let backend = ProgressiveSearchTestBackend(
            account: BrevAccount(id: "a", displayName: "Mailbox", emailAddress: "me@example.org"),
            folders: [inbox, sent, trash], cachedHeaders: [byName, byEmail, bySubject, sentHit, trashed],
            scriptedUpdates: [
                MailSearchUpdate(headers: preview, coverage: .cached, replacesResults: true),
                MailSearchUpdate(headers: server, coverage: .server),
                MailSearchUpdate(headers: [], coverage: .server, isComplete: true),
            ],
            scriptedReturn: server
        )
        let query = SearchQuery(text: "Sun", folderID: allMailboxes ? nil : inbox.id, execution: .cacheThenServer)
        var state = MailSearchProgressState()
        let request = state.begin(sources: [source])
        let target = source
        let results = try await MailSearchExecution.run(
            backend: backend, query: query, sourceID: nil,
            semanticIndex: LocalSemanticSearchIndex(enableNativeEmbeddings: false)
        ) { update in
            await MainActor.run {
                _ = state.apply(update, source: target, request: request)
                #expect(state.headers(for: target).contains { $0.id == "name" })
            }
        }
        let expected = ["name", "email", "Sunday"] + (allMailboxes ? ["sent", "server"] : [])
        #expect(results.map(\.id).sorted() == expected.sorted())
        #expect(state.headers(for: target).map(\.id).sorted() == expected.sorted())
        #expect(state.cachedSourceCount == (allMailboxes ? 0 : 1))
        #expect(state.unverifiedSourceCount == (allMailboxes ? 1 : 0))
        #expect(!state.isSearching)
    }

    @MainActor
    @Test("serverOnly progressive search never mixes in cached semantic hits and keeps pure server coverage")
    func serverOnlyPreservesPureServerResults() async throws {
        let account = BrevAccount(id: "acc-srv", displayName: "Henrik", emailAddress: "henrik@ogard.no")
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let serverHit = MessageHeader(
            id: "m-server-1",
            threadID: "t-srv",
            folderID: "INBOX",
            from: Correspondent(name: "Airline", email: "info@airline.example"),
            subject: "Flight confirmation",
            snippet: "Confirmed",
            date: Date(timeIntervalSince1970: 3000)
        )
        let cachedSemanticOnly = MessageHeader(
            id: "m-sem-only",
            threadID: "t-sem",
            folderID: "INBOX",
            from: Correspondent(name: "SAS", email: "noreply@sas.no"),
            subject: "Boarding Pass SK402",
            snippet: "Oslo to London Seat 12A PNR X9K2L",
            date: Date(timeIntervalSince1970: 1000)
        )
        let backend = ProgressiveSearchTestBackend(
            account: account,
            folders: [inbox],
            cachedHeaders: [serverHit, cachedSemanticOnly],
            scriptedUpdates: [
                MailSearchUpdate(headers: [serverHit], coverage: .server, replacesResults: true, isComplete: false),
                MailSearchUpdate(headers: [], coverage: .server, replacesResults: false, isComplete: true)
            ],
            scriptedReturn: [serverHit]
        )

        var state = MailSearchProgressState()
        let request = state.begin(sources: [source])
        let localIndex = LocalSemanticSearchIndex(enableNativeEmbeddings: false)
        let targetSource = source

        let results = try await MailSearchExecution.run(
            backend: backend,
            query: SearchQuery(text: "flight confirmation", execution: .serverOnly),
            sourceID: nil,
            semanticIndex: localIndex,
            onUpdate: { update in
                await MainActor.run {
                    _ = state.apply(update, source: targetSource, request: request)
                }
            }
        )

        #expect(results.map(\.id) == ["m-server-1"])
        #expect(state.headers(for: source).map(\.id) == ["m-server-1"])
        #expect(!state.isSearching)
        #expect(state.cachedSourceCount == 0)
        #expect(state.unverifiedSourceCount == 0)
    }

    @MainActor
    @Test("cacheThenServer does not label cached semantic augmentation as pure server coverage")
    func cacheThenServerDistinguishesSemanticCoverage() async throws {
        let account = BrevAccount(id: "acc-hybrid", displayName: "Henrik", emailAddress: "henrik@ogard.no")
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let serverHit = MessageHeader(
            id: "m-server-1",
            threadID: "t-srv",
            folderID: "INBOX",
            from: Correspondent(name: "Airline", email: "info@airline.example"),
            subject: "Flight confirmation",
            snippet: "Confirmed",
            date: Date(timeIntervalSince1970: 3000)
        )
        let cachedSemanticOnly = MessageHeader(
            id: "m-sem-only",
            threadID: "t-sem",
            folderID: "INBOX",
            from: Correspondent(name: "SAS", email: "noreply@sas.no"),
            subject: "Boarding Pass SK402",
            snippet: "Oslo to London Seat 12A PNR X9K2L",
            date: Date(timeIntervalSince1970: 1000)
        )
        let mixedBackend = ProgressiveSearchTestBackend(
            account: account,
            folders: [inbox],
            cachedHeaders: [serverHit, cachedSemanticOnly],
            scriptedUpdates: [
                MailSearchUpdate(headers: [serverHit], coverage: .server, replacesResults: true, isComplete: false),
                MailSearchUpdate(headers: [], coverage: .server, replacesResults: false, isComplete: true)
            ],
            scriptedReturn: [serverHit]
        )

        var mixedState = MailSearchProgressState()
        let mixedReq = mixedState.begin(sources: [source])
        let targetSource = source
        let mixedResults = try await MailSearchExecution.run(
            backend: mixedBackend,
            query: SearchQuery(text: "flight confirmation", execution: .cacheThenServer),
            sourceID: nil,
            semanticIndex: LocalSemanticSearchIndex(enableNativeEmbeddings: false),
            onUpdate: { update in
                await MainActor.run {
                    _ = mixedState.apply(update, source: targetSource, request: mixedReq)
                }
            }
        )
        #expect(Set(mixedResults.map(\.id)) == ["m-server-1", "m-sem-only"])
        #expect(Set(mixedState.headers(for: source).map(\.id)) == ["m-server-1", "m-sem-only"])
        #expect(!mixedState.isSearching)
        #expect(mixedState.unverifiedSourceCount == 1)

        // When the server returns no lexical matches and only offline cached semantic recall matches,
        // final coverage must report `.cached` rather than `.server`.
        let cacheOnlySemanticBackend = ProgressiveSearchTestBackend(
            account: account,
            folders: [inbox],
            cachedHeaders: [cachedSemanticOnly],
            scriptedUpdates: [
                MailSearchUpdate(headers: [], coverage: .server, replacesResults: false, isComplete: true)
            ],
            scriptedReturn: []
        )
        var semanticOnlyState = MailSearchProgressState()
        let semReq = semanticOnlyState.begin(sources: [source])
        let semResults = try await MailSearchExecution.run(
            backend: cacheOnlySemanticBackend,
            query: SearchQuery(text: "flight confirmation", execution: .cacheThenServer),
            sourceID: nil,
            semanticIndex: LocalSemanticSearchIndex(enableNativeEmbeddings: false),
            onUpdate: { update in
                await MainActor.run {
                    _ = semanticOnlyState.apply(update, source: targetSource, request: semReq)
                }
            }
        )
        #expect(semResults.map(\.id) == ["m-sem-only"])
        #expect(semanticOnlyState.headers(for: source).map(\.id) == ["m-sem-only"])
        #expect(!semanticOnlyState.isSearching)
        #expect(semanticOnlyState.cachedSourceCount == 1)
    }

    @Test("offline semantic augmentation fails closed if Trash exclusion lookup fails")
    func semanticAugmentationFailsClosedOnTrashEnumerationError() async throws {
        let account = BrevAccount(id: "acc-fail", displayName: "Henrik", emailAddress: "henrik@ogard.no")
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let trash = Folder(id: "TRASH", name: "Trash", role: .trash)
        let cachedSemanticOnly = MessageHeader(
            id: "m-sem-only",
            threadID: "t-sem",
            folderID: "INBOX",
            from: Correspondent(name: "SAS", email: "noreply@sas.no"),
            subject: "Boarding Pass SK402",
            snippet: "Oslo to London Seat 12A PNR X9K2L",
            date: Date(timeIntervalSince1970: 1000)
        )
        let backend = ProgressiveSearchTestBackend(
            account: account,
            folders: [inbox, trash],
            cachedHeaders: [cachedSemanticOnly],
            scriptedUpdates: [
                MailSearchUpdate(headers: [], coverage: .cached, replacesResults: true, isComplete: true)
            ],
            scriptedReturn: [],
            failFolderSearchIDs: ["TRASH"]
        )
        let results = try await MailSearchExecution.run(
            backend: backend,
            query: SearchQuery(text: "flight confirmation", execution: .cacheOnly),
            sourceID: nil,
            semanticIndex: LocalSemanticSearchIndex(enableNativeEmbeddings: false),
            onUpdate: { _ in }
        )
        #expect(results.isEmpty)
    }

    @MainActor
    @Test("M-11 & M-12: negated queries skip offline semantic recall and progressive cached pages fuse once at completion")
    func negatedQueriesSkipSemanticRecallAndProgressiveFusesOnce() async throws {
        let account = BrevAccount(id: "acc-neg", displayName: "Henrik", emailAddress: "henrik@ogard.no")
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let trash = Folder(id: "TRASH", name: "Trash", role: .trash)
        let boardingPass = MessageHeader(
            id: "m-boarding",
            threadID: "t-1",
            folderID: "INBOX",
            from: Correspondent(name: "SAS", email: "noreply@sas.no"),
            subject: "Boarding Pass SK402",
            snippet: "Oslo to London boarding gate 12",
            date: Date(timeIntervalSince1970: 3000)
        )
        let p1 = MessageHeader(
            id: "m-p1",
            threadID: "t-2",
            folderID: "INBOX",
            from: Correspondent(name: "Airline", email: "info@airline.example"),
            subject: "Flight confirmation Oslo",
            snippet: "Booking reference 111",
            date: Date(timeIntervalSince1970: 2000)
        )
        let p2 = MessageHeader(
            id: "m-p2",
            threadID: "t-3",
            folderID: "INBOX",
            from: Correspondent(name: "Airline", email: "info@airline.example"),
            subject: "Flight confirmation Bergen",
            snippet: "Booking reference 222",
            date: Date(timeIntervalSince1970: 1000)
        )

        // M-11: Negated query `flight -boarding` must NOT run semantic recall and must NOT pull m-boarding back in.
        let negBackend = ProgressiveSearchTestBackend(
            account: account,
            folders: [inbox, trash],
            cachedHeaders: [boardingPass, p1],
            scriptedUpdates: [
                MailSearchUpdate(headers: [p1], coverage: .cached, replacesResults: true, isComplete: true)
            ],
            scriptedReturn: [p1]
        )
        let negResults = try await MailSearchExecution.run(
            backend: negBackend,
            query: SearchQuery(text: "flight -boarding", execution: .cacheOnly),
            sourceID: nil,
            semanticIndex: LocalSemanticSearchIndex(enableNativeEmbeddings: false),
            onUpdate: { _ in }
        )
        #expect(negResults.map(\.id) == ["m-p1"])
        #expect(negBackend.recordedFolderSearchCount == 0)

        // M-12: 3 intermediate cached pages + completion must run semantic candidate/exclusion scan ONCE at completion.
        let progBackend = ProgressiveSearchTestBackend(
            account: account,
            folders: [inbox, trash],
            cachedHeaders: [boardingPass, p1, p2],
            scriptedUpdates: [
                MailSearchUpdate(headers: [p1], coverage: .cached, replacesResults: true, isComplete: false),
                MailSearchUpdate(headers: [p2], coverage: .cached, replacesResults: false, isComplete: false),
                MailSearchUpdate(headers: [], coverage: .cached, replacesResults: false, isComplete: true)
            ],
            scriptedReturn: [p1, p2]
        )
        let progResults = try await MailSearchExecution.run(
            backend: progBackend,
            query: SearchQuery(text: "flight confirmation", execution: .cacheOnly),
            sourceID: nil,
            semanticIndex: LocalSemanticSearchIndex(enableNativeEmbeddings: false),
            onUpdate: { _ in }
        )
        #expect(Set(progResults.map(\.id)) == ["m-p1", "m-p2", "m-boarding"])
        // Exactly 2 backend.search calls total: 1 for TRASH exclusion + 1 for INBOX candidates (NOT 2x per page!).
        #expect(progBackend.recordedFolderSearchCount == 2)
    }

    @MainActor
    @Test("Automatic search selection cannot finish editing, even when it changes the reader")
    func automaticSelectionKeepsSearchFocus() {
        let navigation = MailNavigationState(searchText: "sun")
        let old = header("old", 1)
        let hit = header("hit", 2)
        navigation.selectMessage(old, from: [old])
        navigation.replaceCurrentFolderHeaders([hit])
        #expect(navigation.selectedMessageID == hit.id)
        #expect(navigation.openedSearchResultID == 0)
        navigation.didOpenSearchResult()
        #expect(navigation.openedSearchResultID == 1)
        navigation.clearSearch()
        navigation.didOpenSearchResult()
        #expect(navigation.openedSearchResultID == 1)
    }

    private func header(_ id: String, _ date: TimeInterval, threadID: String? = nil) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: threadID ?? id,
            folderID: "INBOX",
            from: Correspondent(email: "sender@example.org"),
            to: [],
            subject: id,
            snippet: "",
            date: Date(timeIntervalSince1970: date)
        )
    }
}

private actor SearchWorkerSignal {
    private var ready = false
    private var waiter: CheckedContinuation<Void, Never>?
    func signal() { ready = true; waiter?.resume(); waiter = nil }
    func wait() async {
        guard !ready else { return }
        await withCheckedContinuation { waiter = $0 }
    }
}

private final class ProgressiveSearchTestBackend: MailBackend, ProgressiveMailSearching, @unchecked Sendable {
    let account: BrevAccount
    private let wrapped: MockBackend
    private let folderList: [Folder]
    private let cachedHeaders: [MessageHeader]
    private let scriptedUpdates: [MailSearchUpdate]
    private let scriptedReturn: [MessageHeader]
    private let failFolderSearchIDs: Set<Folder.ID>
    private let searchCountLock = NSLock()
    private var folderSearchCount = 0

    var recordedFolderSearchCount: Int {
        searchCountLock.withLock { folderSearchCount }
    }

    var capabilities: BackendCapabilities { wrapped.capabilities }
    var extendedCapabilities: BackendExtendedCapabilities { wrapped.extendedCapabilities }

    init(
        account: BrevAccount,
        folders: [Folder],
        cachedHeaders: [MessageHeader],
        scriptedUpdates: [MailSearchUpdate],
        scriptedReturn: [MessageHeader],
        failFolderSearchIDs: Set<Folder.ID> = []
    ) {
        self.account = account
        wrapped = MockBackend(account: account, folders: folders, messagesByFolder: [:])
        folderList = folders
        self.cachedHeaders = cachedHeaders
        self.scriptedUpdates = scriptedUpdates
        self.scriptedReturn = scriptedReturn
        self.failFolderSearchIDs = failFolderSearchIDs
    }

    func extensionService<Service>(_ serviceType: Service.Type) -> Service? {
        if ObjectIdentifier(serviceType) == ObjectIdentifier(ProgressiveMailSearching.self) {
            return self as? Service
        }
        return wrapped.extensionService(serviceType)
    }

    func connect() async throws {}
    func disconnect() async {}
    func folders() async throws -> [Folder] { folderList }
    func refresh(folder: Folder) async throws { _ = folder }

    func messages(in folder: Folder, pageToken: String?) async throws -> (
        headers: [MessageHeader],
        nextPageToken: String?
    ) {
        _ = pageToken
        return (cachedHeaders.filter { $0.folderID == folder.id }, nil)
    }

    func body(for messageID: String) async throws -> MessageBody {
        throw MailBackendError.notFound(id: messageID)
    }

    func setRead(_ isRead: Bool, for messageIDs: [String]) async throws {}
    func setFlagged(_ isFlagged: Bool, for messageIDs: [String]) async throws {}
    func move(messageIDs: [String], to folder: Folder) async throws {}
    func delete(messageIDs: [String]) async throws {}
    func save(draft: Draft) async throws -> Draft { draft }
    func discard(draftID: String) async throws {}
    func send(draft: Draft) async throws -> SendResult { try await wrapped.send(draft: draft) }

    func search(_ query: SearchQuery) async throws -> [MessageHeader] {
        searchCountLock.withLock { folderSearchCount += 1 }
        if let folderID = query.folderID, failFolderSearchIDs.contains(folderID) {
            throw MailBackendError.network(underlying: "Simulated cache exclusion read failure")
        }
        return cachedHeaders.filter { query.matches($0) }
    }

    func searchWithProgress(
        _ query: SearchQuery,
        sourceID _: MailSourceID?,
        onUpdate: @escaping MailSearchProgressHandler
    ) async throws -> [MessageHeader] {
        _ = query
        for update in scriptedUpdates {
            await onUpdate(update)
        }
        return scriptedReturn
    }

    func calendarEvent(from attachmentID: String) async throws -> CalendarEvent {
        try await wrapped.calendarEvent(from: attachmentID)
    }

    func replyToCalendarInvite(messageID: String, response: AttendeeState) async throws {
        try await wrapped.replyToCalendarInvite(messageID: messageID, response: response)
    }

    func subscribeToChanges() -> AsyncStream<MailEvent> {
        AsyncStream { $0.finish() }
    }
}
