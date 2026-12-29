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

@Suite("MessageListSearchDebouncePolicy")
struct MessageListSearchDebouncePolicyTests {
    @Test("canceled tasks cannot begin new search progress")
    func canceledTaskCannotStartSearch() async {
        let request = MessageListSearchRequest(query: "invoice", folderID: "INBOX")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return MessageListSearchStartPolicy.canStartSearch(request: request, activeRequest: nil, isBlocked: false)
        }
        let allowed = await task.value
        #expect(!allowed)
    }

    @Test("attachment-presence and absence searches disclose active fetching", arguments: [false, true])
    func attachmentSearchDisclosureRequiresActiveFetch(hasAttachments: Bool) {
        #expect(
            MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
                query: SearchQuery(hasAttachments: hasAttachments),
                isLoading: true
            )
        )
        #expect(
            !MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
                query: SearchQuery(hasAttachments: hasAttachments, execution: .cacheOnly),
                isLoading: true
            )
        )
        #expect(
            !MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
                query: SearchQuery(hasAttachments: hasAttachments),
                isLoading: false
            )
        )
        #expect(
            !MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
                query: SearchQuery(),
                isLoading: true
            )
        )
    }

    @Test("unified attachment disclosure requires at least one fetching source")
    func unifiedAttachmentDisclosureRequiresFetchingSource() {
        let cacheOnly = SearchQuery(hasAttachments: true, execution: .cacheOnly)
        let server = SearchQuery(hasAttachments: true, execution: .serverOnly)

        #expect(
            MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
                queries: [cacheOnly, server],
                isLoading: true
            )
        )
        #expect(
            !MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
                queries: [cacheOnly],
                isLoading: true
            )
        )
        #expect(
            !MessageListAttachmentSearchDisclosurePolicy.shouldShowDisclosure(
                queries: [server],
                isLoading: false
            )
        )
    }

    @Test("only attachment browsers replace mail search with their own field")
    func attachmentSearchOwnership() {
        #expect(!MessageListSearchFieldPolicy.showsMailSearch(isAllAttachments: true, savedSearchKind: nil))
        #expect(!MessageListSearchFieldPolicy.showsMailSearch(isAllAttachments: false, savedSearchKind: .attachmentSearch))
        #expect(MessageListSearchFieldPolicy.showsMailSearch(isAllAttachments: false, savedSearchKind: .messageSearch))
        #expect(MessageListSearchFieldPolicy.showsMailSearch(isAllAttachments: false, savedSearchKind: nil))
    }

    @Test("iOS search uses the system search field without autocorrection")
    func iOSSearchUsesSystemSearchField() {
        let configuration = MessageListSearchFieldPolicy.configuration(platform: .iOS)

        #expect(configuration.placement == .nativeSearchable)
        #expect(configuration.disablesAutocorrection)
        #expect(configuration.hidesInputAssistant)
        #expect(configuration.chromeHeight == nil)
    }

    @Test("iOS search uses a concise localized prompt with English and Norwegian nb entries")
    func iOSSearchUsesConciseLocalizedPrompt() throws {
        let iosPrompt = MessageListSearchFieldPolicy.searchPrompt(platform: .iOS)
        #expect(iosPrompt == "Search mail or ask…")

        let strings = try LocalizationCatalogTestSupport.loadCatalogStrings()
        let entry = try #require(strings["Search mail or ask…"] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: Any])
        let enValue = ((localizations["en"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
        let nbValue = ((localizations["nb"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
        #expect(enValue == "Search mail or ask…")
        #expect(nbValue == "Søk i e-post eller spør …")
    }

    @Test("category chrome preserves native platform density")
    func categoryChromePreservesNativePlatformDensity() {
        #expect(InboxCategoryBarPresentation.height(platform: .iOS) == 44)
        #expect(InboxCategoryBarPresentation.height(platform: .macOS) == 34)
    }

    @Test("Inbox search uses a short localized placeholder")
    func inboxSearchPrompt() throws {
        let prompt = MessageListSearchFieldPolicy.searchPrompt(platform: .macOS, searchesInbox: true)
        #expect(prompt == "Search inbox")
        let strings = try LocalizationCatalogTestSupport.loadCatalogStrings()
        let entry = try #require(strings[prompt] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: Any])
        let nb = try #require(localizations["nb"] as? [String: Any])
        #expect((nb["stringUnit"] as? [String: Any])?["value"] as? String == "Søk i innboks")
    }

    /// The macOS field is a plain item in the message list column's toolbar
    /// section, never `.searchable`, whose window-level `NSSearchToolbarItem`
    /// re-lays out and collapses to a magnifying glass on its own when the AI
    /// Sidebar column appears.
    @Test("macOS search stays scoped to the message list column")
    func macOSSearchStaysScopedToMessageListColumn() {
        let configuration = MessageListSearchFieldPolicy.configuration(platform: .macOS)

        #expect(configuration.placement == .inPaneField)
        #expect(!configuration.disablesAutocorrection)
        #expect(!configuration.hidesInputAssistant)
        #expect(configuration.chromeHeight == 40)
        #expect(MessageListSearchFieldPolicy.configuration(platform: .macOS, density: .compact).chromeHeight == 32)
        #expect(MessageListSearchFieldPolicy.searchPrompt(platform: .macOS) == "Search Mail")
    }

    /// The macOS search bar sits inside the message list column and opens from
    /// the list toolbar's magnifying-glass button or ⌥⌘F. It stays open while a
    /// query is active (so clicking a result keeps the field editable above the
    /// results) and collapses on end-editing only when empty.
    @Test("in-pane list search stays open with an active query and collapses when empty")
    func inPaneListSearchExpansionAndCollapseRules() {
        #expect(!MessageListSearchExpansionPolicy.isSearchBarVisible(isToggledOpen: false, query: ""))
        #expect(!MessageListSearchExpansionPolicy.isSearchBarVisible(isToggledOpen: false, query: "  \n "))
        #expect(MessageListSearchExpansionPolicy.isSearchBarVisible(isToggledOpen: true, query: ""))
        #expect(MessageListSearchExpansionPolicy.isSearchBarVisible(isToggledOpen: false, query: "peanuts"))
        #expect(MessageListSearchExpansionPolicy.isSearchBarVisible(isToggledOpen: true, query: "peanuts"))

        #expect(MessageListSearchExpansionPolicy.shouldCollapseOnEndEditing(query: ""))
        #expect(MessageListSearchExpansionPolicy.shouldCollapseOnEndEditing(query: " \t "))
        #expect(!MessageListSearchExpansionPolicy.shouldCollapseOnEndEditing(query: "peanuts"))

        #expect(!MessageListSearchExpansionPolicy.showsActiveButtonState(isToggledOpen: false, query: ""))
        #expect(MessageListSearchExpansionPolicy.showsActiveButtonState(isToggledOpen: true, query: ""))
        #expect(MessageListSearchExpansionPolicy.showsActiveButtonState(isToggledOpen: false, query: "peanuts"))

        #expect(MessageListSearchExpansionPolicy.toolbarButtonAction(isToggledOpen: false, query: "") == .openAndFocus)
        #expect(MessageListSearchExpansionPolicy.toolbarButtonAction(isToggledOpen: true, query: "") == .collapse)
        #expect(MessageListSearchExpansionPolicy.toolbarButtonAction(isToggledOpen: true, query: "peanuts") == .focus)
        #expect(MessageListSearchExpansionPolicy.toolbarButtonAction(isToggledOpen: false, query: "peanuts") == .focus)
    }

    @MainActor
    @Test("search focus requests increment monotonically")
    func searchFocusRequestsIncrementMonotonically() {
        let navigation = MailNavigationState()

        #expect(navigation.searchFocusRequestID == 0)
        navigation.requestSearchFocus()
        #expect(navigation.searchFocusRequestID == 1)
        navigation.requestSearchFocus()
        #expect(navigation.searchFocusRequestID == 2)
    }

    @Test("folder scoped search plan anchors and queries selected folder")
    func folderScopedSearchPlanAnchorsAndQueriesSelectedFolder() {
        let sourceID = MailSourceID(accountID: "account-a", mailboxID: "mailbox-a")
        let plan = MessageListSearchPlanPolicy.plan(
            text: "budget",
            sourceID: sourceID,
            selectedFolderID: "inbox",
            execution: .cacheOnly,
            searchAllFolders: false,
            searchScope: .all
        )

        #expect(plan.request == MessageListSearchRequest(
            query: "budget",
            sourceID: sourceID,
            folderID: "inbox",
            execution: .cacheOnly
        ))
        #expect(plan.query?.text == "budget")
        #expect(plan.query?.folderID == "inbox")
        #expect(plan.query?.execution == .cacheOnly)
    }

    @Test("folder phrase overrides the default folder but not the request owner")
    func folderPhraseResolvesWithoutChangingResponseAnchor() throws {
        let sent = Folder(id: "SENT", name: "Outgoing", role: .sent)
        let source = MailSourceID(accountID: "work", mailboxID: "desk")
        func makePlan(_ folders: [Folder]) -> MessageListSearchPlan {
            MessageListSearchPlanPolicy.plan(text: "budget i sendt", sourceID: source, selectedFolderID: "inbox",
                                             execution: .cacheOnly, searchAllFolders: false, searchScope: .all, folders: folders)
        }
        let plan = makePlan([sent])
        #expect(plan.request.folderID == "inbox")
        #expect(plan.request.sourceID == source)
        #expect(plan.query?.folderID == sent.id)
        #expect(plan.query?.text == "budget")
        #expect(makePlan([]).query == nil)
    }

    @Test("all folders search plan keeps selected folder as response anchor and request scope")
    func allFoldersSearchPlanKeepsSelectedFolderAsResponseAnchorAndRequestScope() {
        let sourceID = MailSourceID(accountID: "account-a", mailboxID: "mailbox-a")
        let plan = MessageListSearchPlanPolicy.plan(
            text: "quarterly budget",
            sourceID: sourceID,
            selectedFolderID: "inbox",
            execution: .serverOnly,
            searchAllFolders: true,
            searchScope: .subject
        )

        #expect(plan.request == MessageListSearchRequest(
            query: "quarterly budget",
            sourceID: sourceID,
            searchAllFolders: true,
            searchScope: .subject,
            folderID: "inbox",
            execution: .serverOnly
        ))
        #expect(plan.query?.text == "")
        #expect(plan.query?.subject == "quarterly budget")
        #expect(plan.query?.folderID == nil)
        #expect(plan.query?.execution == .serverOnly)
    }

    @Test("search can start when no search request is active")
    func searchCanStartWhenNoSearchRequestIsActive() {
        #expect(MessageListSearchStartPolicy.canStartSearch(
            request: MessageListSearchRequest(query: "budget", folderID: "inbox"),
            activeRequest: nil,
            isBlocked: false
        ))
    }

    @Test("search cannot start while the same query and folder request is active")
    func searchCannotStartWhileSameQueryAndFolderRequestIsActive() {
        let request = MessageListSearchRequest(query: "budget", folderID: "inbox")

        #expect(!MessageListSearchStartPolicy.canStartSearch(
            request: request,
            activeRequest: request,
            isBlocked: false
        ))
    }

    @Test("search cannot start while root work is active")
    func searchCannotStartWhileRootWorkIsActive() {
        #expect(!MessageListSearchStartPolicy.canStartSearch(
            request: MessageListSearchRequest(query: "budget", folderID: "inbox"),
            activeRequest: nil,
            isBlocked: true
        ))
    }

    @Test("search can start when query or folder changes")
    func searchCanStartWhenQueryOrFolderChanges() {
        let activeRequest = MessageListSearchRequest(query: "budget", folderID: "inbox")

        #expect(MessageListSearchStartPolicy.canStartSearch(
            request: MessageListSearchRequest(query: "travel", folderID: "inbox"),
            activeRequest: activeRequest,
            isBlocked: false
        ))
        #expect(MessageListSearchStartPolicy.canStartSearch(
            request: MessageListSearchRequest(query: "budget", folderID: "archive"),
            activeRequest: activeRequest,
            isBlocked: false
        ))
    }

    @Test("search can start when execution changes")
    func searchCanStartWhenExecutionChanges() {
        let activeRequest = MessageListSearchRequest(
            query: "budget",
            folderID: "inbox",
            execution: .cacheOnly
        )

        #expect(MessageListSearchStartPolicy.canStartSearch(
            request: MessageListSearchRequest(
                query: "budget",
                folderID: "inbox",
                execution: .serverOnly
            ),
            activeRequest: activeRequest,
            isBlocked: false
        ))
    }

    @Test("search can start when all-folder mode or scope changes")
    func searchCanStartWhenAllFolderModeOrScopeChanges() {
        let activeRequest = MessageListSearchRequest(
            query: "budget",
            searchAllFolders: false,
            searchScope: .all,
            folderID: "inbox",
            execution: .cacheThenServer
        )

        #expect(MessageListSearchStartPolicy.canStartSearch(
            request: MessageListSearchRequest(
                query: "budget",
                searchAllFolders: true,
                searchScope: .all,
                folderID: "inbox",
                execution: .cacheThenServer
            ),
            activeRequest: activeRequest,
            isBlocked: false
        ))
        #expect(MessageListSearchStartPolicy.canStartSearch(
            request: MessageListSearchRequest(
                query: "budget",
                searchAllFolders: false,
                searchScope: .subject,
                folderID: "inbox",
                execution: .cacheThenServer
            ),
            activeRequest: activeRequest,
            isBlocked: false
        ))
    }

    @Test("server-capable backends default search to cache then server")
    func serverCapableBackendsDefaultSearchToCacheThenServer() {
        #expect(MessageListSearchExecutionPolicy.defaultExecution(
            capabilities: .serverSideSearch
        ) == .cacheThenServer)
    }

    @Test("server-capable backends expose local auto and server search choices")
    func serverCapableBackendsExposeLocalAutoAndServerSearchChoices() {
        #expect(MessageListSearchExecutionPolicy.availableExecutions(
            capabilities: .serverSideSearch
        ) == [.cacheOnly, .cacheThenServer, .serverOnly])
    }

    @Test("backends without server search default search to cache")
    func backendsWithoutServerSearchDefaultSearchToCache() {
        #expect(MessageListSearchExecutionPolicy.defaultExecution(
            capabilities: []
        ) == .cacheOnly)
    }

    @Test("backends without server search expose only local search choice")
    func backendsWithoutServerSearchExposeOnlyLocalSearchChoice() {
        #expect(MessageListSearchExecutionPolicy.availableExecutions(
            capabilities: []
        ) == [.cacheOnly])
    }

    @Test("message list reconciles default search execution after capability hydration")
    func messageListReconcilesDefaultSearchExecutionAfterCapabilityHydration() {
        let reconciled = MessageListSearchExecutionPolicy.reconciledExecution(
            current: .cacheOnly,
            hasUserSelection: false,
            capabilities: .serverSideSearch
        )
        let userSelectedLocal = MessageListSearchExecutionPolicy.reconciledExecution(
            current: .cacheOnly,
            hasUserSelection: true,
            capabilities: .serverSideSearch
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

    @Test("message list falls back when selected server search becomes unavailable")
    func messageListFallsBackWhenSelectedServerSearchBecomesUnavailable() {
        let reconciled = MessageListSearchExecutionPolicy.reconciledExecution(
            current: .serverOnly,
            hasUserSelection: true,
            capabilities: []
        )

        #expect(reconciled == SearchExecutionReconciliation(
            execution: .cacheOnly,
            hasUserSelection: false
        ))
    }

    @Test("search execution chips label local auto and server distinctly")
    func searchExecutionChipsLabelLocalAutoAndServerDistinctly() {
        #expect(SearchExecution.cacheOnly.messageListTitle == "On this device")
        #expect(SearchExecution.cacheThenServer.messageListTitle == "Automatic")
        #expect(SearchExecution.serverOnly.messageListTitle == "On the server")
        #expect(SearchExecution.cacheOnly.messageListSymbolName == "internaldrive")
        #expect(SearchExecution.cacheThenServer.messageListSymbolName == "arrow.triangle.2.circlepath")
        #expect(SearchExecution.serverOnly.messageListSymbolName == "network")
    }

    @Test("fallback policy treats rejected IMAP search as local fallback")
    func fallbackPolicyTreatsRejectedIMAPSearchAsLocalFallback() {
        #expect(MessageListSearchFallbackPolicy.shouldApplyLocalFallback(
            for: IMAPClientError.commandFailed(
                command: "UID SEARCH",
                response: "BAD unsupported search key"
            ),
            execution: .cacheThenServer
        ))
        #expect(MessageListSearchFallbackPolicy.shouldApplyLocalFallback(
            for: IMAPClientError.unsupportedSearchCriterion("attachments"),
            execution: .cacheThenServer
        ))
        #expect(MessageListSearchFallbackPolicy.shouldApplyLocalFallback(
            for: MailBackendError.notConnected,
            execution: .cacheThenServer
        ))
        #expect(!MessageListSearchFallbackPolicy.shouldApplyLocalFallback(
            for: MailBackendError.authenticationRequired,
            execution: .cacheThenServer
        ))
        #expect(!MessageListSearchFallbackPolicy.shouldApplyLocalFallback(
            for: IMAPClientError.authenticationFailed("bad credentials"),
            execution: .cacheThenServer
        ))
    }

    @Test("fallback policy does not hide explicit server search failures")
    func fallbackPolicyDoesNotHideExplicitServerSearchFailures() {
        #expect(!MessageListSearchFallbackPolicy.shouldApplyLocalFallback(
            for: IMAPClientError.commandFailed(
                command: "UID SEARCH",
                response: "BAD unsupported search key"
            ),
            execution: .serverOnly
        ))
        #expect(!MessageListSearchFallbackPolicy.shouldApplyLocalFallback(
            for: MailBackendError.notConnected,
            execution: .serverOnly
        ))
        #expect(MessageListSearchFallbackPolicy.shouldApplyLocalFallback(
            for: MailBackendError.notConnected,
            execution: .cacheOnly
        ))
    }

    @Test("cancelled debounce does not continue search")
    func cancelledDebounceDoesNotContinueSearch() async {
        let shouldContinue = await MessageListSearchDebouncePolicy.waitForDebounce { _ in
            throw CancellationError()
        }

        #expect(shouldContinue == false)
    }

    @Test("completed debounce continues unchanged search query")
    func completedDebounceContinuesUnchangedSearchQuery() async {
        let shouldContinue = await MessageListSearchDebouncePolicy.waitForDebounce { _ in
        }

        #expect(shouldContinue == true)
        #expect(MessageListSearchDebouncePolicy.isCurrentSearch(
            requestedQuery: "budget",
            currentSearchText: "  budget \n"
        ))
    }

    @Test("changed or blank search text does not continue old query")
    func changedOrBlankSearchTextDoesNotContinueOldQuery() {
        #expect(!MessageListSearchDebouncePolicy.isCurrentSearch(
            requestedQuery: "budget",
            currentSearchText: "budget update"
        ))
        #expect(!MessageListSearchDebouncePolicy.isCurrentSearch(
            requestedQuery: "budget",
            currentSearchText: " \n\t "
        ))
    }

    @Test("search responses only apply to the same query and folder")
    func searchResponsesOnlyApplyToSameQueryAndFolder() {
        let request = MessageListSearchRequest(query: "budget", folderID: "inbox")

        #expect(MessageListSearchDebouncePolicy.canApplySearchResponse(
            request: request,
            activeRequest: request,
            currentSearchText: " budget ",
            currentFolderID: "inbox"
        ))

        #expect(!MessageListSearchDebouncePolicy.canApplySearchResponse(
            request: request,
            activeRequest: request,
            currentSearchText: "budget",
            currentFolderID: "archive"
        ))

        #expect(!MessageListSearchDebouncePolicy.canApplySearchResponse(
            request: request,
            activeRequest: request,
            currentSearchText: "quarterly budget",
            currentFolderID: "inbox"
        ))
    }

    @Test("search responses only apply to the same source")
    func searchResponsesOnlyApplyToSameSource() {
        let sourceA = MailSourceID(accountID: "account-a", mailboxID: "mailbox-a")
        let sourceB = MailSourceID(accountID: "account-b", mailboxID: "mailbox-b")
        let request = MessageListSearchRequest(
            query: "budget",
            sourceID: sourceA,
            folderID: "inbox"
        )

        #expect(MessageListSearchDebouncePolicy.canApplySearchResponse(
            request: request,
            activeRequest: request,
            currentSearchText: "budget",
            currentSourceID: sourceA,
            currentFolderID: "inbox"
        ))

        #expect(!MessageListSearchDebouncePolicy.canApplySearchResponse(
            request: request,
            activeRequest: request,
            currentSearchText: "budget",
            currentSourceID: sourceB,
            currentFolderID: "inbox"
        ))
    }

    @Test("changed or missing active search request rejects stale search response")
    func changedOrMissingActiveSearchRequestRejectsStaleSearchResponse() {
        let request = MessageListSearchRequest(query: "budget", folderID: "inbox")

        #expect(!MessageListSearchDebouncePolicy.canApplySearchResponse(
            request: request,
            activeRequest: MessageListSearchRequest(query: "travel", folderID: "inbox"),
            currentSearchText: "budget",
            currentFolderID: "inbox"
        ))
        #expect(!MessageListSearchDebouncePolicy.canApplySearchResponse(
            request: request,
            activeRequest: nil,
            currentSearchText: "budget",
            currentFolderID: "inbox"
        ))
    }

    @Test("local/auto search uses shorter debounce than explicit server-only search and throttles partial updates")
    @MainActor
    func searchDebounceUsesShorterLocalDelayAndThrottlesPartials() {
        #expect(MessageListSearchDebouncePolicy.delayNanoseconds(for: .cacheOnly) == 100_000_000)
        #expect(MessageListSearchDebouncePolicy.delayNanoseconds(for: .cacheThenServer) == 100_000_000)
        #expect(MessageListSearchDebouncePolicy.delayNanoseconds(for: .serverOnly) == 250_000_000)

        let throttle = SearchPartialUpdateThrottle(minimumInterval: 0.032)
        let t0 = Date(timeIntervalSince1970: 1000)
        #expect(throttle.shouldPublishNow(now: t0))
        #expect(!throttle.shouldPublishNow(now: t0.addingTimeInterval(0.01)))
        #expect(throttle.shouldPublishNow(now: t0.addingTimeInterval(0.04)))
    }
}
