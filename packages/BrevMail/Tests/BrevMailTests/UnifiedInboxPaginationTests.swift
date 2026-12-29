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

@Suite("Unified Inbox pagination")
struct UnifiedInboxPaginationTests {
    @Test("a mixed-account page can land above older mail and only a strict tail disables repositioning")
    func mixedAccountPage() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        func item(_ n: Int, account: String = "a") -> UnifiedInboxItem {
            Self.item(sourceID: Self.sourceID(account: account, mailbox: "primary"), folder: inbox,
                      messageID: String(n), date: Date(timeIntervalSince1970: Double(n)))
        }
        let previous = [item(10), item(7), item(3, account: "b")]
        let mixed = UnifiedInboxPagination.mergePage([item(5), item(8), item(3)], into: previous)
        #expect(mixed.items.map(\.id) == [item(10), item(8), item(7), item(5), item(3, account: "b"), item(3)].map(\.id))
        #expect(!mixed.tailOnly)
        let tail = UnifiedInboxPagination.mergePage([item(1), item(2)], into: previous)
        #expect(tail.items == previous + [item(2), item(1)])
        #expect(tail.tailOnly)
        #expect(UnifiedInboxPagination.mergePage([], into: previous).items.sharesRetainedBuffer(with: previous))
    }

    @Test("page cursors preserve source context for later pages")
    func pageCursorsPreserveSourceContextForLaterPages() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let archive = Folder(id: "archive", name: "Archive", role: .archive)
        let section = MailSourceSection(
            id: Self.sourceID(account: "account-a", mailbox: "mailbox-a"),
            account: BrevAccount(
                id: "account-a",
                displayName: "Ada",
                emailAddress: "ada@example.org"
            ),
            mailbox: Mailbox(
                id: "mailbox-a",
                email: "ada@example.org",
                displayName: "Personal",
                isPrimary: true
            ),
            folders: [inbox, archive]
        )

        let cursor = UnifiedInboxPageCursor(
            section: section,
            inbox: inbox,
            nextPageToken: "next-1"
        )

        #expect(cursor.sourceID == section.id)
        #expect(cursor.inbox == inbox)
        #expect(cursor.sourceTitle == "Personal")
        #expect(cursor.sourceSubtitle == "ada@example.org")
        #expect(cursor.archiveFolder == archive)
        #expect(cursor.nextPageToken == "next-1")
    }

    @Test("appending a page de-duplicates by source and message and keeps newest first")
    func appendingPageDeduplicatesAndSortsNewestFirst() {
        let sourceA = Self.sourceID(account: "account-a", mailbox: "mailbox-a")
        let sourceB = Self.sourceID(account: "account-b", mailbox: "mailbox-b")
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let existing = [
            Self.item(
                sourceID: sourceA,
                folder: folder,
                messageID: "old",
                date: Date(timeIntervalSince1970: 10)
            ),
            Self.item(
                sourceID: sourceB,
                folder: folder,
                messageID: "shared",
                date: Date(timeIntervalSince1970: 20)
            ),
        ]
        let nextPage = [
            Self.item(
                sourceID: sourceA,
                folder: folder,
                messageID: "new",
                date: Date(timeIntervalSince1970: 30)
            ),
            Self.item(
                sourceID: sourceA,
                folder: folder,
                messageID: "old",
                date: Date(timeIntervalSince1970: 10)
            ),
            Self.item(
                sourceID: sourceB,
                folder: folder,
                messageID: "shared",
                date: Date(timeIntervalSince1970: 40)
            ),
        ]

        let merged = UnifiedInboxPagination.appendUniquePage(nextPage, to: existing)

        #expect(merged.map(\.id) == [
            "account-a:mailbox-a:new",
            "account-b:mailbox-b:shared",
            "account-a:mailbox-a:old",
        ])
    }

    @Test("a concurrent wake append survives first-page publication without changing its cursor")
    func concurrentWakeAppendPreservesFirstPageCursor() {
        let sourceA = Self.sourceID(account: "account-a", mailbox: "mailbox-a")
        let sourceB = Self.sourceID(account: "account-b", mailbox: "mailbox-b")
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let section = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])
        let cursor = UnifiedInboxPageCursor(
            section: section,
            inbox: inbox,
            nextPageToken: "next-page"
        )
        let pageItems = cursor.items(from: [Self.header(id: "newest", folderID: inbox.id)])
        let staleLoaded = Self.item(
            sourceID: sourceA,
            folder: inbox,
            messageID: "stale",
            date: Date(timeIntervalSince1970: 5)
        )
        let woken = Self.item(
            sourceID: sourceA,
            folder: inbox,
            messageID: "woken",
            date: Date(timeIntervalSince1970: 10)
        )
        let collidingOtherSource = Self.item(
            sourceID: sourceB,
            folder: inbox,
            messageID: "woken",
            date: Date(timeIntervalSince1970: 20)
        )

        let published = UnifiedInboxPagination.preservingConcurrentItems(
            [staleLoaded, pageItems[0], woken, collidingOtherSource],
            in: pageItems,
            from: [sourceA],
            baselineItemIDs: [staleLoaded.id]
        )

        #expect(published.map(\.id) == [pageItems[0].id, woken.id])
        #expect(cursor.nextPageToken == "next-page")
    }

    @Test("load more starts near the bottom when a source has another page")
    func loadMoreStartsNearBottomWhenSourceHasAnotherPage() {
        let folder = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let items = (0 ..< 12).map { index in
            Self.item(
                sourceID: Self.sourceID(account: "account-a", mailbox: "mailbox-a"),
                folder: folder,
                messageID: "message-\(index)",
                date: Date(timeIntervalSince1970: TimeInterval(index))
            )
        }

        #expect(UnifiedInboxPagination.shouldLoadMore(
            visibleIndex: 4,
            visibleCount: items.count,
            hasMore: true,
            isLoadingMore: false,
            searchText: ""
        ))
        #expect(!UnifiedInboxPagination.shouldLoadMore(
            visibleIndex: 3,
            visibleCount: items.count,
            hasMore: true,
            isLoadingMore: false,
            searchText: ""
        ))
        #expect(!UnifiedInboxPagination.shouldLoadMore(
            visibleIndex: 11,
            visibleCount: items.count,
            hasMore: false,
            isLoadingMore: false,
            searchText: ""
        ))
    }

    @Test("server search skips visible sources without search capability")
    func serverSearchSkipsVisibleSourcesWithoutSearchCapability() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let capable = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])
        let unsupported = Self.section(account: "account-b", mailbox: "mailbox-b", folders: [inbox])

        let sources = UnifiedInboxSearchPolicy.searchableSources(
            from: [capable, unsupported],
            execution: .serverOnly,
            capabilities: { sourceID in
                sourceID == capable.id ? .serverSideSearch : []
            }
        )

        #expect(sources.map(\.sourceID) == [capable.id])
        #expect(sources.first?.inbox == inbox)
    }

    @Test("cache search includes visible sources without server search capability")
    func cacheSearchIncludesVisibleSourcesWithoutServerSearchCapability() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let first = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])
        let second = Self.section(account: "account-b", mailbox: "mailbox-b", folders: [inbox])

        let sources = UnifiedInboxSearchPolicy.searchableSources(
            from: [first, second],
            execution: .cacheOnly,
            capabilities: { _ in [] }
        )

        #expect(sources.map(\.sourceID) == [first.id, second.id])
    }

    @Test("unified inbox defaults to auto search when any visible source supports it")
    func unifiedInboxDefaultsToAutoSearchWhenAnyVisibleSourceSupportsIt() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let capable = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])
        let unsupported = Self.section(account: "account-b", mailbox: "mailbox-b", folders: [inbox])

        let execution = UnifiedInboxSearchPolicy.defaultExecution(
            from: [capable, unsupported],
            capabilities: { sourceID in
                sourceID == capable.id ? .serverSideSearch : []
            }
        )

        #expect(execution == .cacheThenServer)
    }

    @Test("unified inbox search helpers default to auto search")
    func unifiedInboxSearchHelpersDefaultToAutoSearch() {
        let sourceID = Self.sourceID(account: "account-a", mailbox: "mailbox-a")
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let capable = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])

        let request = UnifiedInboxSearchRequest(query: "receipt", sourceIDs: [sourceID])
        let sources = UnifiedInboxSearchPolicy.searchableSources(
            from: [capable],
            capabilities: { _ in .serverSideSearch }
        )

        #expect(request.execution == .cacheThenServer)
        #expect(sources.map(\.sourceID) == [capable.id])
    }

    @Test("unified inbox exposes local auto and server when any source supports server search")
    func unifiedInboxExposesLocalAutoAndServerWhenAnySourceSupportsServerSearch() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let capable = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])
        let unsupported = Self.section(account: "account-b", mailbox: "mailbox-b", folders: [inbox])

        let executions = UnifiedInboxSearchPolicy.availableExecutions(
            from: [capable, unsupported],
            capabilities: { sourceID in
                sourceID == capable.id ? .serverSideSearch : []
            }
        )

        #expect(executions == [.cacheOnly, .cacheThenServer, .serverOnly])
    }

    @Test("unified inbox defaults to cache search when no visible source supports server search")
    func unifiedInboxDefaultsToCacheSearchWhenNoVisibleSourceSupportsServerSearch() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let first = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])
        let second = Self.section(account: "account-b", mailbox: "mailbox-b", folders: [inbox])

        let execution = UnifiedInboxSearchPolicy.defaultExecution(
            from: [first, second],
            capabilities: { _ in [] }
        )

        #expect(execution == .cacheOnly)
    }

    @Test("unified inbox exposes only local search when no source supports server search")
    func unifiedInboxExposesOnlyLocalSearchWhenNoSourceSupportsServerSearch() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let first = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])
        let second = Self.section(account: "account-b", mailbox: "mailbox-b", folders: [inbox])

        let executions = UnifiedInboxSearchPolicy.availableExecutions(
            from: [first, second],
            capabilities: { _ in [] }
        )

        #expect(executions == [.cacheOnly])
    }

    @Test("unified inbox search capability key changes when source capabilities hydrate")
    func unifiedInboxSearchCapabilityKeyChangesWhenSourceCapabilitiesHydrate() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let first = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])
        let second = Self.section(account: "account-b", mailbox: "mailbox-b", folders: [inbox])

        let cold = UnifiedInboxSearchPolicy.capabilityKey(
            from: [first, second],
            capabilities: { _ in [] }
        )
        let hydrated = UnifiedInboxSearchPolicy.capabilityKey(
            from: [first, second],
            capabilities: { sourceID in
                sourceID == second.id ? .serverSideSearch : []
            }
        )

        #expect(cold != hydrated)
        #expect(hydrated.contains("\(second.id.accountID):\(second.id.mailboxID):1"))
    }

    @Test("unified inbox reconciles default search execution after source hydration")
    func unifiedInboxReconcilesDefaultSearchExecutionAfterSourceHydration() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let capable = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])
        let unsupported = Self.section(account: "account-b", mailbox: "mailbox-b", folders: [inbox])

        let reconciled = UnifiedInboxSearchPolicy.reconciledExecution(
            current: .cacheOnly,
            hasUserSelection: false,
            from: [capable, unsupported],
            capabilities: { sourceID in
                sourceID == capable.id ? .serverSideSearch : []
            }
        )
        let userSelectedLocal = UnifiedInboxSearchPolicy.reconciledExecution(
            current: .cacheOnly,
            hasUserSelection: true,
            from: [capable, unsupported],
            capabilities: { sourceID in
                sourceID == capable.id ? .serverSideSearch : []
            }
        )

        #expect(reconciled == SearchExecutionReconciliation(
            execution: .cacheThenServer,
            hasUserSelection: false
        ))
        #expect(userSelectedLocal == SearchExecutionReconciliation(
            execution: .cacheOnly,
            hasUserSelection: true
        ))
    }

    @Test("unified inbox falls back when selected server search becomes unavailable")
    func unifiedInboxFallsBackWhenSelectedServerSearchBecomesUnavailable() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let unsupported = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])

        let reconciled = UnifiedInboxSearchPolicy.reconciledExecution(
            current: .serverOnly,
            hasUserSelection: true,
            from: [unsupported],
            capabilities: { _ in [] }
        )

        #expect(reconciled == SearchExecutionReconciliation(
            execution: .cacheOnly,
            hasUserSelection: false
        ))
    }

    @Test("Sent resolves separately per source; a source without Sent cannot return inbox matches")
    func sentPhraseScopesToProviderFolderIDs() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let a = Self.section(account: "a", mailbox: "1", folders: [inbox, Folder(id: "SENT", name: "Sent mail", role: .sent)])
        let b = Self.section(account: "b", mailbox: "1", folders: [inbox, Folder(id: "Utsendt", name: "Utsendt", role: .sent)])
        let c = Self.section(account: "c", mailbox: "1", folders: [inbox])
        for text in ["receipt in Sent", "receipt i Sendt"] {
            let plans = UnifiedInboxSearchPolicy.searchPlans(
                text: text,
                from: [a, b, c],
                execution: .cacheOnly,
                capabilities: { _ in [] }
            ).plans
            #expect(plans.map(\.source.sourceID) == [a.id, b.id])
            #expect(plans.map(\.query.folderID) == ["SENT", "Utsendt"])
            #expect(plans.map(\.query.text) == ["receipt", "receipt"])
        }
    }

    @Test("missing folder roles do not cause server-unavailable warnings")
    func serverOnlyWarningCountsOnlyEligibleSources() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let sent = Folder(id: "sent", name: "Sent", role: .sent)
        let eligible = Self.section(account: "work", mailbox: "1", folders: [inbox, sent])
        let other = Self.section(account: "home", mailbox: "2", folders: [inbox])
        for execution in [SearchExecution.cacheOnly, .cacheThenServer, .serverOnly] {
            let result = UnifiedInboxSearchPolicy.searchPlans(text: "in Sent", from: [eligible, other],
                                                              execution: execution, capabilities: { _ in [] })
            #expect(result.unavailableServerCount == (execution == .serverOnly ? 1 : 0))
        }
    }

    @Test("auto search plans use local search for visible sources without server search")
    func autoSearchPlansUseLocalSearchForVisibleSourcesWithoutServerSearch() throws {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let capable = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])
        let unsupported = Self.section(account: "account-b", mailbox: "mailbox-b", folders: [inbox])

        let plans = UnifiedInboxSearchPolicy.searchPlans(
            text: "receipt",
            from: [capable, unsupported],
            execution: .cacheThenServer,
            capabilities: { sourceID in
                sourceID == capable.id ? .serverSideSearch : []
            }
        ).plans

        #expect(plans.map(\.source.sourceID) == [capable.id, unsupported.id])
        #expect(plans.map(\.query.execution) == [.cacheThenServer, .cacheOnly])
    }

    @Test("unified attachment search disclosure follows per-source execution")
    func unifiedAttachmentSearchDisclosureFollowsPerSourceExecution() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let capable = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])
        let unsupported = Self.section(account: "account-b", mailbox: "mailbox-b", folders: [inbox])

        let autoPlans = UnifiedInboxSearchPolicy.searchPlans(
            text: "with attachments",
            from: [capable, unsupported],
            execution: .cacheThenServer,
            capabilities: { sourceID in
                sourceID == capable.id ? .serverSideSearch : []
            }
        ).plans
        let cachePlans = UnifiedInboxSearchPolicy.searchPlans(
            text: "with attachments",
            from: [capable, unsupported],
            execution: .cacheOnly,
            capabilities: { _ in .serverSideSearch }
        ).plans

        #expect(autoPlans.allSatisfy { $0.query.hasAttachments == true })
        #expect(
            MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
                queries: autoPlans.map(\.query),
                isLoading: true
            )
        )
        #expect(
            !MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
                queries: cachePlans.map(\.query),
                isLoading: true
            )
        )
    }

    @Test("server search plans query only capable visible sources")
    func serverSearchPlansQueryOnlyCapableVisibleSources() throws {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let capable = Self.section(account: "account-a", mailbox: "mailbox-a", folders: [inbox])
        let unsupported = Self.section(account: "account-b", mailbox: "mailbox-b", folders: [inbox])

        let plans = UnifiedInboxSearchPolicy.searchPlans(
            text: "receipt",
            from: [capable, unsupported],
            execution: .serverOnly,
            capabilities: { sourceID in
                sourceID == capable.id ? .serverSideSearch : []
            }
        ).plans

        let plan = try #require(plans.first)
        #expect(plans.count == 1)
        #expect(plan.source.sourceID == capable.id)
        #expect(plan.query.text == "receipt")
        #expect(plan.query.folderID == inbox.id)
        #expect(plan.query.execution == .serverOnly)
    }

    @Test("cross-account default search activates for multi-source folders and spans all folders unless narrowed")
    func crossAccountDefaultSearchPolicyAndPlans() throws {
        #expect(MailCrossAccountSearchPolicy.isActive(
            searchText: "invoice",
            searchAllMailboxes: true,
            visibleSourceCount: 2,
            isSpecialDestination: false
        ))
        #expect(!MailCrossAccountSearchPolicy.isActive(
            searchText: "   ",
            searchAllMailboxes: true,
            visibleSourceCount: 2,
            isSpecialDestination: false
        ))
        #expect(!MailCrossAccountSearchPolicy.isActive(
            searchText: "invoice",
            searchAllMailboxes: false,
            visibleSourceCount: 2,
            isSpecialDestination: false
        ))
        #expect(!MailCrossAccountSearchPolicy.isActive(
            searchText: "invoice",
            searchAllMailboxes: true,
            visibleSourceCount: 1,
            isSpecialDestination: false
        ))
        #expect(!MailCrossAccountSearchPolicy.isActive(
            searchText: "invoice",
            searchAllMailboxes: true,
            visibleSourceCount: 2,
            isSpecialDestination: true
        ))

        let inboxA = Folder(id: "in-a", name: "Inbox", role: .inbox)
        let sentA = Folder(id: "sent-a", name: "Sent", role: .sent)
        let archiveB = Folder(id: "arch-b", name: "Archive", role: .archive)
        let sentB = Folder(id: "sent-b", name: "Sent Items", role: .sent)
        let sectionA = Self.section(account: "a", mailbox: "1", folders: [inboxA, sentA])
        // Source B has no Inbox folder; cross-account all-folders search still includes it.
        let sectionB = Self.section(account: "b", mailbox: "1", folders: [archiveB, sentB])

        let allPlans = UnifiedInboxSearchPolicy.searchPlans(
            text: "invoice pdf",
            from: [sectionA, sectionB],
            execution: .cacheOnly,
            searchAllFolders: true,
            capabilities: { _ in [] }
        ).plans
        #expect(allPlans.map(\.source.sourceID) == [sectionA.id, sectionB.id])
        #expect(allPlans.allSatisfy { $0.query.folderID == nil })
        #expect(allPlans.allSatisfy { $0.query.text == "invoice" })
        #expect(allPlans.map(\.cachedPDFFolders) == [sectionA.folders, sectionB.folders])

        // Explicit folder phrases still narrow every source to its matching folder role.
        let sentPlans = UnifiedInboxSearchPolicy.searchPlans(
            text: "invoice in Sent",
            from: [sectionA, sectionB],
            execution: .cacheOnly,
            searchAllFolders: true,
            capabilities: { _ in [] }
        ).plans
        #expect(sentPlans.map(\.query.folderID) == ["sent-a", "sent-b"])

        // Field scopes (e.g. From) compose cleanly with cross-account search plans.
        let fromPlans = UnifiedInboxSearchPolicy.searchPlans(
            text: "maya",
            from: [sectionA, sectionB],
            execution: .cacheOnly,
            searchAllFolders: true,
            searchScope: .from,
            capabilities: { _ in [] }
        ).plans
        #expect(fromPlans.allSatisfy { $0.query.from == "maya" && $0.query.text.isEmpty && $0.query.folderID == nil })

        // Chip cache produces natural-language chips in cross-account mode even without an inbox folder ID.
        let chips = UnifiedInboxSearchChipsCache().chips(
            text: "invoice from Maya pdf in Sent",
            isSavedSearch: false,
            searchAllFolders: true,
            inboxFolderID: nil,
            execution: .cacheOnly
        )
        #expect(chips.contains { $0.kind == .sender && $0.value == "Maya" })
        #expect(chips.contains { $0.kind == .cachedPDF })
        #expect(chips.contains { $0.kind == .folder && $0.value == "in Sent" })
    }

    @Test("server search result items preserve source and folder identity")
    func serverSearchResultItemsPreserveSourceAndFolderIdentity() throws {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let archive = Folder(id: "archive", name: "Archive", role: .archive)
        let section = Self.section(
            account: "account-a",
            mailbox: "mailbox-a",
            folders: [inbox, archive]
        )
        let source = try #require(UnifiedInboxSearchPolicy.searchableSources(
            from: [section],
            capabilities: { _ in .serverSideSearch }
        ).first)
        let header = Self.header(id: "match", folderID: "archive")

        let items = UnifiedInboxSearchPolicy.items(from: [header], source: source)

        #expect(items.map(\.id) == ["account-a:mailbox-a:match"])
        #expect(items.first?.sourceID == section.id)
        #expect(items.first?.folder == archive)
        #expect(items.first?.archiveFolder == archive)
        #expect(items.first?.sourceTitle == section.title)
        #expect(items.first?.sourceSubtitle == section.subtitle)
    }

    @Test("server search responses reject stale queries and source sets")
    func serverSearchResponsesRejectStaleQueriesAndSourceSets() {
        let sourceA = Self.sourceID(account: "account-a", mailbox: "mailbox-a")
        let sourceB = Self.sourceID(account: "account-b", mailbox: "mailbox-b")
        let request = UnifiedInboxSearchRequest(
            query: "budget",
            sourceIDs: [sourceA, sourceB],
            execution: .serverOnly
        )

        #expect(UnifiedInboxSearchResponsePolicy.canApplySearchResponse(
            request: request,
            activeRequest: request,
            currentSearchText: " budget ",
            currentSourceIDs: [sourceA, sourceB]
        ))

        #expect(!UnifiedInboxSearchResponsePolicy.canApplySearchResponse(
            request: request,
            activeRequest: request,
            currentSearchText: "budget",
            currentSourceIDs: [sourceA]
        ))
        #expect(!UnifiedInboxSearchResponsePolicy.canApplySearchResponse(
            request: request,
            activeRequest: request,
            currentSearchText: "quarterly budget",
            currentSourceIDs: [sourceA, sourceB]
        ))
    }

    @MainActor
    @Test("Waiting local search rejects cleared, changed-source, and cancelled requests")
    func waitingLocalSearchRejectsStaleAndCancelledRequests() async {
        let source = Self.sourceID(account: "account-a", mailbox: "mailbox-a")
        let otherSource = Self.sourceID(account: "account-b", mailbox: "mailbox-b")
        let request = UnifiedInboxSearchRequest(
            query: "quarterly",
            sourceIDs: [source],
            execution: .cacheOnly
        )

        #expect(UnifiedInboxSearchResponsePolicy.canApplySearchResponse(
            request: request,
            activeRequest: request,
            currentSearchText: " quarterly ",
            currentSourceIDs: [source]
        ))
        #expect(!UnifiedInboxSearchResponsePolicy.canApplySearchResponse(
            request: request,
            activeRequest: nil,
            currentSearchText: "",
            currentSourceIDs: [source]
        ))
        #expect(!UnifiedInboxSearchResponsePolicy.canApplySearchResponse(
            request: request,
            activeRequest: request,
            currentSearchText: "quarterly",
            currentSourceIDs: [otherSource]
        ))

        let ownership = MailListLoadOwnership()
        let loadRequest = ownership.begin()
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return ownership.accepts(loadRequest)
        }
        #expect(await cancelled.value == false)
    }

    @Test("an arrival preserves page three, the displaced edge and an independent failed source")
    @MainActor
    func refreshedPages() async throws {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let one = Self.section(account: "one", mailbox: "primary", folders: [inbox])
        let two = Self.section(account: "two", mailbox: "primary", folders: [inbox])
        func headers(_ ids: [String]) -> [MessageHeader] {
            ids.map { Self.header(id: $0, folderID: inbox.id) }
        }
        let initial = UnifiedInboxPageCursor(section: one, inbox: inbox, nextPageToken: "p2", firstHeaders: headers(["a", "b"]))
        let previous = initial.advanced(to: "p4", lastStart: "p3", visited: ["p2", "p3"])
        let other = UnifiedInboxPageCursor(section: two, inbox: inbox, nextPageToken: "retry")
        var cursors = [one.id: previous, two.id: other]
        let loaded = headers(["a", "b", "c", "d", "e", "f"])
        let navigation = MailNavigationState()
        navigation.selectUnifiedInbox()
        navigation.selectMessage(loaded[5], in: one.id, headers: loaded)
        let fresh = headers(["new", "a"])
        let refreshed = UnifiedInboxPageCursor(section: one, inbox: inbox, nextPageToken: "p2", firstHeaders: fresh)
        let page = try await refreshed.merging(fresh, with: previous, loaded: loaded) { token in
            #expect(token == "p2")
            return (headers(["b", "c"]), "p3")
        }
        cursors[one.id] = page.cursor
        #expect(cursors[two.id] == other)
        #expect(page.headers.map(\.id) == ["new", "a", "b", "c", "d", "e", "f"])
        navigation.replaceCurrentFolderHeaders(page.headers)
        #expect(navigation.selectedMessageID == "f")
        #expect(page.cursor.nextPageToken == "p3")
        let older = try await MessageListRefreshMerge.olderPage(
            start: #require(page.cursor.nextPageToken), knownIDs: Set(page.headers.map(\.id)), visited: page.cursor.visited,
            fallbackStart: page.cursor.fallback
        ) { token in
            token == "p3" ? (headers(["d", "e"]), "p4") : (headers(["f", "g"]), nil)
        }
        #expect(older.headers.map(\.id) == ["g"])
        #expect(older.next == nil)
    }

    @Test("failed boundary leaves the prior cursor reusable, unchanged refresh preserves progress")
    func interruptedRefresh() async throws {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let one = Self.section(account: "one", mailbox: "primary", folders: [inbox])
        let loaded = ["a", "b", "c"].map { Self.header(id: $0, folderID: inbox.id) }
        let first = Array(loaded.prefix(2))
        let previous = UnifiedInboxPageCursor(section: one, inbox: inbox, nextPageToken: "two", firstHeaders: first)
            .advanced(to: "three", lastStart: "two", visited: ["two"])
        let changed = [loaded[0], loaded[2]]
        let fresh = UnifiedInboxPageCursor(section: one, inbox: inbox, nextPageToken: "two", firstHeaders: changed)
        do {
            _ = try await fresh.merging(changed, with: previous, loaded: loaded) { _ in throw CancellationError() }
            Issue.record("Unexpected publication after a failed boundary")
        } catch is CancellationError {}
        let repeated = UnifiedInboxPageCursor(section: one, inbox: inbox, nextPageToken: "two", firstHeaders: first)
        let result = try await repeated.merging(first, with: previous, loaded: loaded) { _ in throw CancellationError() }
        #expect(result.cursor.nextPageToken == "three")
        #expect(result.headers == loaded)
        #expect(result.headers.sharesRetainedBuffer(with: loaded))
        var updated = first
        updated[0].isRead.toggle()
        let changedFlag = try await repeated.merging(updated, with: previous, loaded: loaded) { _ in throw CancellationError() }
        #expect(changedFlag.headers[0].isRead == updated[0].isRead)
        #expect(!changedFlag.headers.sharesRetainedBuffer(with: loaded))
        let deleted = try await fresh.merging(changed, with: previous, loaded: loaded) { _ in ([], nil) }
        #expect(deleted.headers == changed)
        #expect(deleted.cursor.nextPageToken == nil)
    }

    @Test("an offline folder refresh retains the same source only")
    func offlineSourceOwnership() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let one = Self.section(account: "one", mailbox: "primary", folders: [inbox])
        let backend = MockBackend(capabilities: [], folders: [inbox], messagesByFolder: [:])
        let cursor = UnifiedInboxPageCursor(
            section: one, inbox: inbox, nextPageToken: "p3", backendIdentity: ObjectIdentifier(backend)
        )
        let offline = MailSourceSection(
            id: one.id, account: one.account, mailbox: one.mailbox, folders: [],
            loadError: FolderLoadError(message: "Offline", isNetworkError: true)
        )
        #expect(cursor.belongs(to: offline, backend: backend))
        let other = Self.section(account: "two", mailbox: "primary", folders: [inbox])
        #expect(!cursor.belongs(to: other, backend: backend))
        let replacement = MockBackend(capabilities: [], folders: [inbox], messagesByFolder: [:])
        #expect(!cursor.belongs(to: one, backend: replacement))
        let empty = Self.section(account: "one", mailbox: "primary", folders: [])
        #expect(!cursor.belongs(to: empty, backend: backend))
    }

    @Test("confirmed removals and flags persist across unchanged refreshes only in the owning inbox")
    func retainedWindowChanges() async throws {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let one = Self.section(account: "one", mailbox: "primary", folders: [inbox])
        let two = Self.section(account: "two", mailbox: "primary", folders: [inbox])
        let backend = MockBackend(capabilities: [], folders: [inbox], messagesByFolder: [:])
        let identity = ObjectIdentifier(backend)
        let loaded = ["a", "b", "c"].map { Self.header(id: $0, folderID: inbox.id) }
        let first = Array(loaded.prefix(1))
        let cursor = UnifiedInboxPageCursor(
            section: one, inbox: inbox, nextPageToken: "two", backendIdentity: identity, firstHeaders: first
        )
        let previous = cursor.advanced(to: "four", lastStart: "three", visited: ["two", "three"])
        let other = UnifiedInboxPageCursor(section: two, inbox: inbox, nextPageToken: nil)
        let cursors = [one.id: previous, two.id: other]
        let rows = cursor.items(from: loaded) + other.items(from: loaded)
        let archive = UnifiedInboxWindowChange(origin: .source(one.id), folderID: inbox.id, removed: ["c"])
        let remaining = try #require(archive.applying(to: rows, cursors: cursors))
        #expect(archive.applying(to: remaining.items, cursors: cursors) == nil)
        var starred = loaded[1]
        starred.isFlagged.toggle()
        let change = UnifiedInboxWindowChange(origin: .backend(identity), folderID: inbox.id, updated: ["b": starred])
        let amended = try #require(change.applying(to: remaining.items, cursors: cursors))
        #expect(amended.items.filter { $0.sourceID == two.id }.map(\.header) == loaded)
        let headers = amended.items.filter { $0.sourceID == one.id }.map(\.header)
        let page = try await cursor.merging(first, with: previous, loaded: headers) { _ in throw CancellationError() }
        #expect(page.headers == [loaded[0], starred])
        #expect(page.cursor.nextPageToken == "four")
        let wrongFolder = UnifiedInboxWindowChange(origin: .source(one.id), folderID: "sent", removed: ["a"])
        #expect(wrongFolder.applying(to: rows, cursors: cursors) == nil)
        let ambiguous = UnifiedInboxPageCursor(section: two, inbox: inbox, nextPageToken: nil, backendIdentity: identity)
        #expect(change.applying(to: rows, cursors: [one.id: previous, two.id: ambiguous]) == nil)
    }

    @Test("bulk undo keeps original headers and sends one refresh per source and folder")
    func mutationGroups() {
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let sent = Folder(id: "sent", name: "Sent", role: .sent)
        let one = Self.sourceID(account: "one", mailbox: "primary")
        let two = Self.sourceID(account: "two", mailbox: "primary")
        let items = [(one, inbox, "a"), (two, inbox, "a"), (one, sent, "b"), (one, inbox, "c")].map {
            Self.item(sourceID: $0.0, folder: $0.1, messageID: $0.2, date: .distantPast)
        }
        let groups = UnifiedInboxMutationGroup.ordered(items)
        #expect(groups.map(\.headers) == [[items[0].header, items[3].header], [items[1].header], [items[2].header]])
        #expect(groups.map(\.sourceID) == [one, two, one])
        #expect(groups.first?.event(removing: true) == .messagesRemoved(folderID: "inbox", messageIDs: ["a", "c"]))
        #expect(groups.last?.event(removing: false) == .messagesUpdated(folderID: "sent", messageIDs: ["b"]))
    }

    private static func sourceID(account: String, mailbox: String) -> MailSourceID {
        MailSourceID(accountID: account, mailboxID: mailbox)
    }

    private static func item(
        sourceID: MailSourceID,
        folder: Folder,
        messageID: String,
        date: Date
    ) -> UnifiedInboxItem {
        UnifiedInboxItem(
            sourceID: sourceID,
            folder: folder,
            header: MessageHeader(
                id: messageID,
                threadID: messageID,
                folderID: folder.id,
                from: Correspondent(email: "sender@example.org"),
                subject: messageID,
                snippet: "Preview",
                date: date
            ),
            sourceTitle: "Mailbox",
            sourceSubtitle: "mailbox@example.org",
            archiveFolder: nil
        )
    }

    private static func section(
        account: String,
        mailbox: String,
        folders: [Folder]
    ) -> MailSourceSection {
        MailSourceSection(
            id: sourceID(account: account, mailbox: mailbox),
            account: BrevAccount(
                id: account,
                displayName: account,
                emailAddress: "\(account)@example.org"
            ),
            mailbox: Mailbox(
                id: mailbox,
                email: "\(mailbox)@example.org",
                displayName: mailbox,
                isPrimary: true
            ),
            folders: folders
        )
    }

    private static func header(id: String, folderID: String) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: id,
            folderID: folderID,
            from: Correspondent(email: "sender@example.org"),
            subject: id,
            snippet: "Preview",
            date: Date(timeIntervalSince1970: 100)
        )
    }
}
