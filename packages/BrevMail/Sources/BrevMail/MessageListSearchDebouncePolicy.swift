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
import BrevDesign
import BrevSettings
import CoreGraphics
import Foundation

enum MessageListSearchFieldPlatform: Equatable, Sendable {
    case iOS
    case macOS
}

enum MessageListSearchFieldPlacement: Equatable, Sendable {
    case inPaneField
    case nativeSearchable
}

struct MessageListSearchFieldConfiguration: Equatable, Sendable {
    let placement: MessageListSearchFieldPlacement
    let disablesAutocorrection: Bool
    let hidesInputAssistant: Bool
    let chromeHeight: CGFloat?
}

enum MessageListSearchFieldPolicy {
    /// Both attachment destinations own a local query and file-type filter.
    static func showsMailSearch(isAllAttachments: Bool, savedSearchKind: SmartMailboxKind?) -> Bool {
        !isAllAttachments && savedSearchKind != .attachmentSearch
    }

    /// Only name the inbox when the query is actually limited to inboxes.
    static func searchPrompt(platform: MessageListSearchFieldPlatform, searchesInbox: Bool = false) -> String {
        switch platform {
        case .iOS:
            String(localized: "Search mail or ask…", bundle: .module)
        case .macOS:
            if searchesInbox {
                String(localized: "Search inbox", bundle: .module)
            } else {
                String(localized: "Search Mail", bundle: .module)
            }
        }
    }

    static func configuration(
        platform: MessageListSearchFieldPlatform, density: MailboxListDensity = .platformDefault
    ) -> MessageListSearchFieldConfiguration {
        switch platform {
        case .iOS:
            // The system search field (`.searchable`): the OS owns the height, Cancel,
            // scope bar, tokens and suggestions (audit Q1).
            MessageListSearchFieldConfiguration(
                placement: .nativeSearchable,
                disablesAutocorrection: true,
                hidesInputAssistant: true,
                chromeHeight: nil
            )
        case .macOS:
            // An in-pane `NSSearchField` pinned at the top of the message list
            // column (revealed from the list toolbar's magnifying-glass button
            // or ⌥⌘F). Keeping the field inside the list
            // column places input, scope controls, and results together without
            // crowding the reader toolbar or collapsing when the AI Sidebar opens.
            MessageListSearchFieldConfiguration(
                placement: .inPaneField,
                disablesAutocorrection: false,
                hidesInputAssistant: false,
                chromeHeight: MailListTypography(density: density).searchSize.height
            )
        }
    }
}

enum InboxCategoryBarPresentation {
    static func height(platform: MessageListSearchFieldPlatform) -> CGFloat {
        switch platform {
        case .iOS: 44
        case .macOS: 34
        }
    }
}

/// Action taken when the user clicks the macOS message-list search button.
enum MessageListSearchToolbarAction: Equatable, Sendable {
    case openAndFocus
    case focus
    case collapse
}

/// Drives the macOS collapsible in-pane message-list search bar.
///
/// The list toolbar shows a magnifying-glass button next to Filter. Opening
/// search (or setting a query programmatically, e.g. "Show all from sender")
/// reveals the full-width search field directly at the top of the message list
/// column. The bar stays open while a query is active so clicking results keeps
/// the field editable above them, and collapses back when empty.
enum MessageListSearchExpansionPolicy {
    /// Whether the in-pane search bar should be visible above the message list.
    static func isSearchBarVisible(isToggledOpen: Bool, query: String) -> Bool {
        isToggledOpen || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Ending editing collapses the search bar only when the query is empty,
    /// keeping active searches visible and editable while browsing results.
    static func shouldCollapseOnEndEditing(query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether the list toolbar search button should display its active tint.
    static func showsActiveButtonState(isToggledOpen: Bool, query: String) -> Bool {
        isSearchBarVisible(isToggledOpen: isToggledOpen, query: query)
    }

    /// Resolves clicking the list toolbar search button: closed opens and
    /// focuses; open and empty collapses; open with an active query refocuses
    /// without discarding the query.
    static func toolbarButtonAction(
        isToggledOpen: Bool,
        query: String
    ) -> MessageListSearchToolbarAction {
        guard isSearchBarVisible(isToggledOpen: isToggledOpen, query: query) else {
            return .openAndFocus
        }
        return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? .collapse
            : .focus
    }
}

struct MessageListSearchRequest: Equatable, Sendable {
    let query: String
    let sourceID: MailSourceID?
    let searchAllFolders: Bool
    let searchScope: SearchScope
    /// The selected folder at request time. This anchors response application
    /// to the same visible folder, even when the query itself searches all
    /// folders.
    let folderID: String?
    let execution: SearchExecution

    init(
        query: String,
        sourceID: MailSourceID? = nil,
        searchAllFolders: Bool = false,
        searchScope: SearchScope = .all,
        folderID: String?,
        execution: SearchExecution = .cacheOnly
    ) {
        self.query = query
        self.sourceID = sourceID
        self.searchAllFolders = searchAllFolders
        self.searchScope = searchScope
        self.folderID = folderID
        self.execution = execution
    }
}

struct MessageListSearchPlan: Equatable, Sendable {
    let request: MessageListSearchRequest
    let query: SearchQuery?
    let searchesCachedPDFs: Bool
}

enum MessageListAttachmentSearchDisclosurePolicy {
    static func shouldShowDisclosure(query: SearchQuery, isLoading: Bool) -> Bool {
        shouldShowDisclosure(queries: [query], isLoading: isLoading)
    }

    static func shouldShowDisclosure(queries: [SearchQuery], isLoading: Bool) -> Bool {
        isLoading && queries.contains {
            $0.hasAttachments != nil && $0.execution != .cacheOnly
        }
    }
}

struct SearchExecutionReconciliation: Equatable, Sendable {
    let execution: SearchExecution
    let hasUserSelection: Bool
}

enum MessageListSearchPlanPolicy {
    static func plan(
        text: String,
        sourceID: MailSourceID?,
        selectedFolderID: Folder.ID?,
        execution: SearchExecution,
        searchAllFolders: Bool,
        searchScope: SearchScope,
        folders: [Folder] = []
    ) -> MessageListSearchPlan {
        let request = MessageListSearchRequest(
            query: text,
            sourceID: sourceID,
            searchAllFolders: searchAllFolders,
            searchScope: searchScope,
            folderID: selectedFolderID,
            execution: execution
        )
        let plan = MessageListSearchQueryPolicy.plan(
            text: text,
            folderID: searchAllFolders ? nil : selectedFolderID,
            execution: execution,
            searchScope: searchScope
        )
        return MessageListSearchPlan(
            request: request,
            query: plan.resolvedQuery(in: folders),
            searchesCachedPDFs: plan.searchesCachedPDFs
        )
    }
}

enum MessageListSearchStartPolicy {
    static func canStartSearch(
        request: MessageListSearchRequest,
        activeRequest: MessageListSearchRequest?,
        replacesActiveRequest: Bool = false,
        isBlocked: Bool
    ) -> Bool {
        !Task.isCancelled && !isBlocked && (replacesActiveRequest || activeRequest != request)
    }
}

enum MessageListSearchExecutionPolicy {
    static func defaultExecution(capabilities: BackendCapabilities) -> SearchExecution {
        capabilities.contains(.serverSideSearch) ? .cacheThenServer : .cacheOnly
    }

    static func availableExecutions(capabilities: BackendCapabilities) -> [SearchExecution] {
        guard capabilities.contains(.serverSideSearch) else {
            return [.cacheOnly]
        }
        return [.cacheOnly, .cacheThenServer, .serverOnly]
    }

    static func reconciledExecution(
        current: SearchExecution,
        hasUserSelection: Bool,
        capabilities: BackendCapabilities
    ) -> SearchExecutionReconciliation {
        let available = availableExecutions(capabilities: capabilities)
        let defaultExecution = defaultExecution(capabilities: capabilities)
        guard available.contains(current) else {
            return SearchExecutionReconciliation(
                execution: defaultExecution,
                hasUserSelection: false
            )
        }
        return SearchExecutionReconciliation(
            execution: hasUserSelection ? current : defaultExecution,
            hasUserSelection: hasUserSelection
        )
    }
}

enum MessageListSearchFallbackPolicy {
    static func shouldApplyLocalFallback(
        for error: any Error,
        execution: SearchExecution
    ) -> Bool {
        guard execution != .serverOnly else { return false }
        if let backendError = error as? MailBackendError {
            switch backendError {
            case .notSupported, .notConnected, .network:
                return true
            case .authenticationRequired,
                 .notFound,
                 .permissionDenied,
                 .quotaExceeded,
                 .rateLimited,
                 .credentialStoreUnavailable,
                 .backendSpecific:
                return false
            }
        }
        if let imapError = error as? IMAPClientError {
            switch imapError {
            case .authenticationFailed, .invalidServerKind:
                return false
            case .connectionLimitExceeded,
                 .unsupportedTLSMode,
                 .unsupportedSearchCriterion,
                 .commandNotSupported,
                 .connectionRejected,
                 .commandFailed,
                 .malformedResponse,
                 .transport,
                 .serverBye,
                 .idleNotSupported:
                return true
            }
        }
        return false
    }
}

enum MessageListSearchDebouncePolicy {
    /// Short debounce for local/cache-first searches so cached results appear promptly.
    static let delayNanoseconds: UInt64 = 100_000_000
    /// Longer debounce for explicit server-only searches to avoid spamming remote queries.
    static let serverOnlyDelayNanoseconds: UInt64 = 250_000_000

    static func delayNanoseconds(for execution: SearchExecution) -> UInt64 {
        execution == .serverOnly ? serverOnlyDelayNanoseconds : delayNanoseconds
    }

    static func waitForDebounce(
        execution: SearchExecution = .cacheThenServer,
        sleep: @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) async -> Bool {
        do {
            try await sleep(delayNanoseconds(for: execution))
            return true
        } catch {
            return false
        }
    }

    static func isCurrentSearch(
        requestedQuery: String,
        currentSearchText: String
    ) -> Bool {
        MessageListReloadPolicy.operation(
            forSearchText: currentSearchText
        ) == .search(query: requestedQuery)
    }

    static func canApplySearchResponse(
        request: MessageListSearchRequest,
        activeRequest: MessageListSearchRequest?,
        currentSearchText: String,
        currentSourceID: MailSourceID? = nil,
        currentFolderID: String?
    ) -> Bool {
        activeRequest == request
            && request.sourceID == currentSourceID
            && request.folderID == currentFolderID
            && isCurrentSearch(
                requestedQuery: request.query,
                currentSearchText: currentSearchText
            )
    }
}

/// Coalesces rapid streaming search-page updates to at most one UI publication
/// per ~32 ms while publishing the first partial batch immediately.
@MainActor
final class SearchPartialUpdateThrottle {
    private let minimumInterval: TimeInterval
    private var lastPublishTime: Date?

    init(minimumInterval: TimeInterval = 0.032) {
        self.minimumInterval = minimumInterval
    }

    func shouldPublishNow(now: Date = Date()) -> Bool {
        guard let lastPublishTime else {
            self.lastPublishTime = now
            return true
        }
        guard now.timeIntervalSince(lastPublishTime) >= minimumInterval else {
            return false
        }
        self.lastPublishTime = now
        return true
    }
}
