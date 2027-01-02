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
import BrevSettings
import Combine
import Foundation
import Observation

/// Top-level mutable navigation state shared by the mail UI.
///
/// One instance per scene. Holds the selected folder, the selected
/// message (within that folder), the current search query, and any
/// presented sheet. Views observe this directly via `@Bindable`.
///
/// `@Observable` requires iOS 17 / macOS 14, which Brev targets
/// (ADR-0004). No Combine, no `@StateObject`.
@Observable
@MainActor
public final class MailNavigationState {
    public nonisolated static let unifiedInboxFolderID = "__brev_unified_inbox"
    public nonisolated static let todaySmartViewFolderID = "__brev_smart_today"
    public nonisolated static let flaggedSmartViewFolderID = "__brev_smart_flagged"
    public nonisolated static let snoozedSmartViewFolderID = "__brev_smart_snoozed"
    public nonisolated static let doneSmartViewFolderID = "__brev_smart_done"
    public nonisolated static let vipSmartViewFolderID = "__brev_smart_vip"
    public nonisolated static let subscriptionsSmartViewFolderID = "__brev_smart_subscriptions"
    /// Stable navigation identifier for the cache-backed Waiting view.
    public nonisolated static let waitingSmartViewFolderID = "__brev_smart_waiting"
    public nonisolated static let allAttachmentsSmartViewFolderID = "__brev_smart_all_attachments"
    public nonisolated static let assistantDestinationFolderID = "__brev_assistant"
    private static let homeFolderID = "__brev_home"
    static let launchHomeKey = "mail.home.openAtLaunch"
    private static let savedSearchFolderIDPrefix = "__brev_saved_search_"

    public enum Sheet: Hashable, Sendable {
        case themePicker
        case compose
        #if os(iOS)
        /// The profile editor. On the Mac it is a page in Settings.
        case profiles
        #endif
        /// Pending offline mutations (outbox) — retry or discard.
        case outbox
        /// Editable system task handoff for a message.
        case createTask(header: MessageHeader, sourceID: MailSourceID?)
        /// Prefilled local-rule editor seeded from a message.
        case createRule(header: MessageHeader, sourceID: MailSourceID?)
        /// Prefilled calendar-event editor seeded from a message.
        case createMeeting(header: MessageHeader, sourceID: MailSourceID?)
        /// Local note editor for a message.
        case messageNote(header: MessageHeader, sourceID: MailSourceID?)
        /// Local follow-up reminder picker for a message.
        case followUp(header: MessageHeader, sourceID: MailSourceID?)
        /// Move-to quick chooser for the given message IDs.
        case moveTo(messageIDs: [String], sourceID: MailSourceID?, currentFolderID: Folder.ID?, sender: String? = nil)
        /// Copy-to quick chooser for the given message IDs.
        case copyTo(messageIDs: [String], sourceID: MailSourceID?, currentFolderID: Folder.ID?)
        /// Local-folder destination chooser for a Copy to Local Folder run.
        case copyToLocal(messageIDs: [String], sourceID: MailSourceID?, fromFolderID: Folder.ID?)
        /// Local-folder destination chooser for a Move to Local Folder run.
        case moveToLocal(messageIDs: [String], sourceID: MailSourceID?, fromFolderID: Folder.ID?)
        /// Read-only metadata inspector for a single message.
        case messageProperties(header: MessageHeader, sourceID: MailSourceID?)
        /// Read-only raw RFC 822 source viewer for a single message.
        case viewSource(header: MessageHeader, sourceID: MailSourceID?)
        /// Read-only header block viewer for a single message.
        case showHeaders(header: MessageHeader, sourceID: MailSourceID?)
        /// Keyboard-shortcut reference, presented on iPadOS from the Help
        /// command menu (#79); macOS uses a dedicated window instead.
        case keyboardShortcuts
    }

    /// The currently selected account/mailbox source. Folder and
    /// message identifiers are only unique within this scope.
    public var selectedSourceID: MailSourceID? {
        didSet {
            if oldValue != selectedSourceID {
                restoredSelectionHeader = nil
                translation.target = nil
            }
        }
    }

    /// The currently selected folder, or `nil` while folders load.
    public var selectedFolderID: Folder.ID? {
        didSet { if oldValue != selectedFolderID { restoredSelectionHeader = nil } }
    }

    /// The currently selected message in the selected folder, or `nil`
    /// while nothing is open in the reading pane.
    public var selectedMessageID: MessageHeader.ID? {
        didSet {
            if (oldValue == nil) != (selectedMessageID == nil) { hasSelectedMessage = selectedMessageID != nil }
            if selectedMessageID == nil {
                if isReadingFocused { isReadingFocused = false }
                if isFindingInMessage { isFindingInMessage = false }
            } else if selectedMessageID != oldValue {
                if isFindingInMessage { isFindingInMessage = false }
            }
            readerSelectionRevision &+= 1
            if oldValue != selectedMessageID {
                restoredSelectionHeader = nil
                translation.target = nil
            }
            syncSelectedHeader()
        }
    }

    let translation = ReaderTranslationSelection()
    var isReadingFocused = false
    var isFindingInMessage = false

    /// Selection presence changes only when the reader opens or closes.
    private(set) var hasSelectedMessage = false

    var readerExpansionSelectionID: MessageHeader.ID?

    /// Whether the list on screen shows each conversation as one row, placed by its newest message.
    @ObservationIgnored var listGroupsConversations = false

    /// Distinguishes a user selection made while an asynchronous mutation is pending.
    public private(set) var readerSelectionRevision = 0

    /// Search query bound to the message list search field. Empty string
    /// means "no filter".
    ///
    /// This is the composed query every list reads: the text the user typed
    /// plus the phrases of any search tokens (audit Q2). Assigning it replaces
    /// the whole query, so the typed text becomes `searchFreeText` and the
    /// tokens are dropped.
    public var searchText: String {
        get { MailSearchTokens.composedText(freeText: searchFreeText, tokens: searchTokens) }
        set {
            if !searchTokens.isEmpty {
                searchTokens = []
            }
            if searchFreeText != newValue {
                searchFreeText = newValue
            }
        }
    }

    /// The text in the search field, without the token phrases.
    var searchFreeText: String {
        didSet {
            if oldValue != searchFreeText { restoredSelectionHeader = nil }
            syncHasActiveSearch()
        }
    }

    /// Predicate tokens in the iOS search field. They compose into `searchText`.
    var searchTokens: [MailSearchToken] = [] {
        didSet {
            if oldValue != searchTokens { restoredSelectionHeader = nil }
            syncHasActiveSearch()
        }
    }

    /// Lightweight presence flag updated only on empty↔non-empty query transitions
    /// so `BrevMailRootView` and list rows do not invalidate on every keystroke.
    public private(set) var hasActiveSearch = false

    private func syncHasActiveSearch() {
        let active = !searchTokens.isEmpty
            || !searchFreeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if active != hasActiveSearch {
            hasActiveSearch = active
        }
    }

    /// Field scope chosen in the search options menu (shared across folder and
    /// cross-account search surfaces so changing mailbox scope preserves it).
    var searchFieldScope: SearchScope = .all

    /// The field scope applied to the typed text: an iOS field token wins over
    /// the options-bar selection.
    var searchScope: SearchScope {
        let tokenScope = MailSearchTokens.searchScope(for: searchTokens)
        return tokenScope == .all ? searchFieldScope : tokenScope
    }

    /// Search every mailbox across visible accounts by default (#296).
    /// Narrowing to "This folder" / "Current mailbox" flips this to `false`;
    /// clearing search or switching folders restores the default `true`.
    var searchAllMailboxes = true

    /// True while `BrevMailRootView` is hosting cross-account search in
    /// `UnifiedInboxListView` rather than a single-account `MessageListView`.
    var isCrossAccountSearchListActive = false

    /// Updates the mailbox search scope, restoring the origin folder when
    /// narrowing back from a cross-account search result (#296, ADR-0041).
    func setSearchAllMailboxes(_ searchAll: Bool) {
        searchAllMailboxes = searchAll
        if !searchAll {
            restoreSearchOriginIfNeeded()
        }
    }

    /// Turns predicates typed into the field into tokens, as iOS Mail does when you submit.
    func commitSearch(now: Date = Date(), calendar: Calendar = .current) {
        guard searchScope == .all else { return }
        let extraction = MailSearchTokens.extract(from: searchFreeText, now: now, calendar: calendar)
        guard !extraction.tokens.isEmpty else { return }
        var updated = searchTokens
        for token in extraction.tokens {
            MailSearchTokens.add(token, to: &updated)
        }
        searchTokens = updated
        searchFreeText = extraction.remainingText
    }

    /// Clears the query, its tokens, and resets the mailbox and field scopes to default.
    func clearSearch() {
        searchTokens = []
        searchFreeText = ""
        searchFieldScope = .all
        searchAllMailboxes = true
        restoreSearchOriginIfNeeded()
    }

    /// Restores the physical folder the user was browsing before opening a
    /// cross-account search result, clearing stale reader state only when the
    /// open message belongs to another source or folder.
    func restoreSearchOriginIfNeeded() {
        guard let origin = searchOriginSourceFolderID else { return }
        let sameOrigin = selectedSourceID == origin.sourceID && selectedFolderID == origin.folderID
        searchOriginSourceFolderID = nil
        selectedCollectionFolderID = nil
        selectedSourceID = origin.sourceID
        selectedFolderID = origin.folderID
        if !sameOrigin {
            selectedMessageID = nil
            readerExpansionSelectionID = nil
            currentFolderHeaders = []
            restoredSelectionHeader = nil
            isAwaitingFolderHeaders = true
            endSelection()
        }
    }

    // A confirmed restored message may sit outside the first refreshed page.
    // Keep its reader header until that page reaches it or selection changes.
    @ObservationIgnored private var restoredSelectionHeader: MessageHeader?

    /// Incremented when a menu command or shortcut asks the message list
    /// search field to take focus. The field observes the counter rather than
    /// a boolean so repeated requests re-focus even when it is already first
    /// responder.
    public var searchFocusRequestID = 0

    // A refresh can move selection to a different row. Only opening a result
    // explicitly should end editing and add the query to recent searches.
    private(set) var openedSearchResultID = 0

    func didOpenSearchResult() {
        if hasActiveSearch { openedSearchResultID += 1 }
    }

    /// Quick-filter selection for the visible message list.
    ///
    /// Owned here rather than by the list views themselves so the macOS window
    /// toolbar can host the filter control the way Mail does, while the list
    /// that applies the filter stays a child of the message list column.
    var mailboxFilter = MailboxFilterQuery.none

    /// Active search execution shared across the visible mail surfaces so
    /// cross-pane shortcuts can force local-only search before a query runs.
    public var searchExecution: SearchExecution

    /// Tracks whether `searchExecution` came from an explicit user or shortcut
    /// choice rather than backend capability defaults.
    public var hasUserSelectedSearchExecution: Bool

    /// Currently presented sheet, if any.
    public var presentedSheet: Sheet?

    /// A reply docked under the reader instead of a sheet (#302). It keeps its
    /// own context, so selecting another message or closing an unrelated sheet
    /// leaves it as it is. It closes only through `dismissInlineReply()`.
    public private(set) var inlineReply: InlineReplyContext?

    /// Incremented each time a compose sheet is intentionally opened.
    /// Root view code uses this to tie async compose completions back
    /// to the mailbox context that launched them.
    public var composePresentationID: Int

    /// When the user opens compose as a reply, this is set so the
    /// sheet can prefill recipients + subject. Cleared on dismiss.
    public var composeReplyTo: MessageHeader?

    /// Whether the reply compose sheet targets just the sender or
    /// all visible recipients.
    public var composeReplyMode: ComposeReplyMode

    /// When the user opens compose as a forward, this is set so the
    /// sheet can prefill the subject. Cleared on dismiss.
    public var composeForwardOf: MessageHeader?

    /// Source that launched compose, when known. Used for unified/smart
    /// views where the selected folder is not itself source-scoped.
    public var composeSourceID: MailSourceID?

    /// Prefill for a new compose sheet opened from an external input
    /// such as the iOS share extension. Cleared on dismiss.
    public var composePrefill: ComposePrefill?

    /// Existing draft being re-opened for editing, when the user activates
    /// a message inside the Drafts folder. Cleared on dismiss.
    public var composeDraft: Draft? {
        didSet {
            composeDraftAttachments = []
            composeDraftIsServerSourced = false
        }
    }

    var composeDraftAttachments: [MIMEMessageAttachment] = []

    /// True when `composeDraft` came from the server body (ADR-0093).
    var composeDraftIsServerSourced = false

    /// Headers currently loaded for the selected folder. Owned by
    /// `MessageListView` after each load so the detail pane can look
    /// up the selected message and thread peers without re-fetching
    /// headers from the backend. Cleared when the folder changes.
    public var currentFolderHeaders: [MessageHeader] {
        didSet {
            if !isUpdatingHeaderMetadata,
               !currentFolderHeaders.sharesRetainedBuffer(with: oldValue) {
                let prefixMatch = isAppendingCurrentFolderHeadersTail
                    ? (matchesIDs: true, matchesThreads: true)
                    : Self.prefixExtensionMatch(oldValue, in: currentFolderHeaders)
                if headerIndexByIDCache != nil, prefixMatch.matchesIDs {
                    for position in oldValue.count ..< currentFolderHeaders.count {
                        let id = currentFolderHeaders[position].id
                        if headerIndexByIDCache?[id] == nil {
                            headerIndexByIDCache?[id] = position
                        }
                    }
                } else {
                    headerIndexByIDCache = nil
                }
                if threadIndicesByThreadIDCache != nil,
                   prefixMatch.matchesIDs,
                   prefixMatch.matchesThreads {
                    for position in oldValue.count ..< currentFolderHeaders.count {
                        let threadID = currentFolderHeaders[position].threadID
                        threadIndicesByThreadIDCache?[threadID, default: []].append(position)
                    }
                } else {
                    threadIndicesByThreadIDCache = nil
                }
            } else if isUpdatingHeaderMetadata, !isUpdatingHeaderMetadataPreservingThreads {
                threadIndicesByThreadIDCache = nil
            }
            let nonEmpty = !currentFolderHeaders.isEmpty
            if nonEmpty != hasCurrentFolderHeaders {
                hasCurrentFolderHeaders = nonEmpty
            }
            syncSelectedHeader()
        }
    }

    private static func prefixExtensionMatch(
        _ prefix: [MessageHeader],
        in candidate: [MessageHeader]
    ) -> (matchesIDs: Bool, matchesThreads: Bool) {
        guard !prefix.isEmpty, candidate.count > prefix.count else {
            return (false, false)
        }
        var matchesThreads = true
        for index in prefix.indices {
            if prefix[index].id != candidate[index].id {
                return (false, false)
            }
            if matchesThreads, prefix[index].threadID != candidate[index].threadID {
                matchesThreads = false
            }
        }
        return (true, matchesThreads)
    }

    /// Appends a tail page to `currentFolderHeaders` while extending `headerIndexByIDCache` in `O(tail.count)`.
    public func appendCurrentFolderHeaders(_ tail: [MessageHeader]) {
        guard !tail.isEmpty else { return }
        isAppendingCurrentFolderHeadersTail = true
        defer { isAppendingCurrentFolderHeadersTail = false }
        currentFolderHeaders.append(contentsOf: tail)
    }

    /// Adopt a verified tail append from the list without appending the same
    /// page to another copy of the folder, or rechecking every prior ID.
    func adoptAppendedHeaders(_ extended: [MessageHeader], after previous: [MessageHeader]) {
        guard currentFolderHeaders.sharesRetainedBuffer(with: previous), previous.count < extended.count else {
            replaceCurrentFolderHeaders(extended)
            return
        }
        isAppendingCurrentFolderHeadersTail = true
        defer { isAppendingCurrentFolderHeadersTail = false }
        currentFolderHeaders = extended
    }

    /// An unfiltered list can use the reader's existing index. Filtered
    /// projections need all source IDs, including messages the reader omits.
    func pageMembership(for headers: [MessageHeader]) -> (MessageHeader.ID) -> Bool {
        if headers.sharesRetainedBuffer(with: currentFolderHeaders) {
            if let first = headers.first { _ = currentFolderIndex(of: first.id) }
            if let index = headerIndexByIDCache { return { index[$0] != nil } }
        }
        return Set(headers.lazy.map(\.id)).contains
    }

    /// Lightweight presence flag updated only when `currentFolderHeaders` transitions
    /// between empty and non-empty, so root views can check usability without
    /// invalidating on every scroll pagination page.
    public private(set) var hasCurrentFolderHeaders = false

    /// Lazily built position of each header ID (first occurrence wins, as
    /// with `first(where:)`). The reader reads `selectedHeader` several times
    /// per render; a linear scan of a 10k-message folder each time added up.
    @ObservationIgnored private var headerIndexByIDCache: [MessageHeader.ID: Int]?
    /// Lazily built positions of headers sharing each `threadID`, eliminating
    /// the `O(N)` folder scan in `syncSelectedHeader()` on every `J`/`K` step.
    @ObservationIgnored private var threadIndicesByThreadIDCache: [String: [Int]]?

    @ObservationIgnored private var isUpdatingHeaderMetadata = false
    @ObservationIgnored private var isUpdatingHeaderMetadataPreservingThreads = false
    @ObservationIgnored private var isUpdatingUnrelatedThreadMetadata = false
    @ObservationIgnored private var isAppendingCurrentFolderHeadersTail = false

    private func currentFolderIndex(of id: MessageHeader.ID) -> Int? {
        if headerIndexByIDCache == nil {
            var index: [MessageHeader.ID: Int] = [:]
            index.reserveCapacity(currentFolderHeaders.count)
            for (position, header) in currentFolderHeaders.enumerated() where index[header.id] == nil {
                index[header.id] = position
            }
            headerIndexByIDCache = index
        }
        return headerIndexByIDCache?[id]
    }

    private func currentThreadHeaders(for threadID: String) -> [MessageHeader] {
        if threadIndicesByThreadIDCache == nil {
            var index: [String: [Int]] = [:]
            index.reserveCapacity(min(currentFolderHeaders.count, 4096))
            for (position, header) in currentFolderHeaders.enumerated() {
                index[header.threadID, default: []].append(position)
            }
            threadIndicesByThreadIDCache = index
        }
        guard let positions = threadIndicesByThreadIDCache?[threadID], !positions.isEmpty else {
            return []
        }
        if positions.count == 1 {
            return [currentFolderHeaders[positions[0]]]
        }
        return positions
            .map { currentFolderHeaders[$0] }
            .sorted { $0.date < $1.date }
    }

    /// Monotonic token incremented whenever the UI asks to move keyboard
    /// focus into the message list (macOS: activating a mailbox from the
    /// sidebar, e.g. Return or → on a leaf row). `MessageListView` and
    /// `UnifiedInboxListView` observe the token and claim container focus so
    /// arrow keys drive the list — the same hand-off Apple Mail performs when a
    /// mailbox is opened.
    public var messageListFocusRequestID = 0

    /// Last `messageListFocusRequestID` already claimed or cancelled. Kept
    /// unobserved so claiming focus never invalidates views reading navigation.
    @ObservationIgnored private var handledMessageListFocusRequestID = 0

    /// Requests keyboard focus move into the message list.
    public func requestMessageListFocus() {
        messageListFocusRequestID += 1
    }

    /// Whether a list-focus request is still waiting to be claimed or cancelled.
    var hasPendingMessageListFocusRequest: Bool {
        messageListFocusRequestID != handledMessageListFocusRequestID
    }

    /// Consumes a pending list-focus request once. Returns `true` only when
    /// `requestMessageListFocus()` ran since the last claim or cancellation,
    /// so a list that mounts or finishes loading after the request fired still
    /// takes focus while later search result transitions leave search focused.
    func consumePendingMessageListFocusRequest() -> Bool {
        guard hasPendingMessageListFocusRequest else {
            return false
        }
        handledMessageListFocusRequestID = messageListFocusRequestID
        return true
    }

    /// Cancels any unconsumed list-focus request (e.g. once the user explicitly
    /// moves focus into the search field).
    func cancelPendingMessageListFocusRequest() {
        handledMessageListFocusRequestID = messageListFocusRequestID
    }

    /// Multi-selection in the message list. Empty means single-select
    /// mode (the row tap drives the detail pane). Non-empty means the
    /// list is in bulk-action mode.
    public var bulkSelection: Set<MessageHeader.ID>

    /// Whether the list was put into selection mode explicitly (the phone's
    /// Select button or a row's Select action). Stays on while the selection
    /// is empty so unticking the last row does not end the mode; Cancel or a
    /// completed bulk action ends it via `endSelection()`.
    public var isSelecting = false

    /// Whether rows show selection circles: explicit selection mode, or any
    /// bulk selection (the macOS keyboard path never sets `isSelecting`).
    public var isInSelectionMode: Bool {
        isSelecting || !bulkSelection.isEmpty
    }

    /// Enters selection mode, optionally ticking the first row.
    public func beginSelection(selecting id: MessageHeader.ID? = nil) {
        isSelecting = true
        if let id {
            bulkSelection.insert(id)
        }
    }

    /// Leaves selection mode and clears the selection.
    public func endSelection() {
        if isSelecting { isSelecting = false }
        if !bulkSelection.isEmpty { bulkSelection.removeAll() }
    }

    /// Bulk handlers the message list publishes for the reader pane's
    /// "N messages selected" buttons. Not observed: the list refreshes it
    /// whenever the selection changes, which is also when the pane renders.
    @ObservationIgnored var bulkSelectionActions: MailBulkSelectionActions?

    /// Forward confirmed changes to this scene's retained inbox pages.
    let unifiedInboxChange = PassthroughSubject<UnifiedInboxWindowChange, Never>()

    #if os(macOS)
    /// A reader key asks this scene's mounted merged list to step in its live display order.
    let unifiedReaderStep = PassthroughSubject<Bool, Never>()
    #endif

    /// Incremented when a command or toolbar action asks the current
    /// message list to reload its visible folder.
    public var reloadRequestID: Int

    /// True after a folder or mailbox switch clears `selectedMessageID` and
    /// before the new folder delivers its first header page. Prevents the
    /// macOS reading pane from tearing down `MessageDetailView` / `WKWebView`
    /// and launching a `TodayPageView` digest scan during the transient gap.
    public private(set) var isAwaitingFolderHeaders = false

    /// Incremental unread-count delta emitted by a locally initiated read-flag
    /// update (such as `applyOpenReadPolicy`) so the root can adjust sidebar
    /// and Dock badges immediately without a full folder reload.
    public struct LocalUnreadCountDelta: Equatable, Sendable {
        public let sequence: Int
        public let sourceID: MailSourceID?
        public let folderID: Folder.ID
        public let delta: Int
    }

    /// Locally initiated read-flag mutation so `MessageListView` and
    /// `UnifiedInboxListView` patch their in-memory arrays in place without
    /// waiting for a full folder reload.
    public struct LocalReadStateMutation: Equatable, Sendable {
        public let sequence: Int
        public let sourceID: MailSourceID?
        public let folderID: Folder.ID
        public let messageIDs: [MessageHeader.ID]
        public let isRead: Bool
    }

    public private(set) var lastLocalUnreadCountDelta: LocalUnreadCountDelta?
    public private(set) var lastLocalReadStateMutation: LocalReadStateMutation?

    private struct LocalReadEcho {
        let accountID: String?
        let folderID: Folder.ID
        var messageIDs: Set<MessageHeader.ID>
        let recordedAt: ContinuousClock.Instant
    }

    @ObservationIgnored private var localUnreadDeltaSequence = 0
    @ObservationIgnored private var localReadMutationSequence = 0
    @ObservationIgnored private var pendingLocalReadEchoes: [LocalReadEcho] = []
    private static let localReadEchoWindow: Duration = .seconds(5)
    private static let maxLocalReadEchoes = 64

    public init(
        selectedSourceID: MailSourceID? = nil,
        selectedFolderID: Folder.ID? = nil,
        selectedMessageID: MessageHeader.ID? = nil,
        searchText: String = "",
        searchExecution: SearchExecution = .cacheOnly,
        hasUserSelectedSearchExecution: Bool = false,
        presentedSheet: Sheet? = nil,
        composePresentationID: Int = 0,
        composeReplyMode: ComposeReplyMode = .sender,
        composeSourceID: MailSourceID? = nil,
        currentFolderHeaders: [MessageHeader] = [],
        bulkSelection: Set<MessageHeader.ID> = [],
        reloadRequestID: Int = 0
    ) {
        self.selectedSourceID = selectedSourceID
        self.selectedFolderID = selectedFolderID
        self.selectedMessageID = selectedMessageID
        hasSelectedMessage = selectedMessageID != nil
        readerExpansionSelectionID = selectedMessageID
        searchFreeText = searchText
        hasActiveSearch = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.searchExecution = searchExecution
        self.hasUserSelectedSearchExecution = hasUserSelectedSearchExecution
        self.presentedSheet = presentedSheet
        self.composePresentationID = composePresentationID
        self.composeReplyMode = composeReplyMode
        self.composeSourceID = composeSourceID
        self.currentFolderHeaders = currentFolderHeaders
        hasCurrentFolderHeaders = !currentFolderHeaders.isEmpty
        self.bulkSelection = bulkSelection
        self.reloadRequestID = reloadRequestID
        syncSelectedHeader()
    }

    /// Lightweight command-relevant projection of `selectedHeader` (#269).
    ///
    /// Menu commands and reader toolbar controls only depend on selection
    /// presence, folder membership, read state, and flag state — not message
    /// ID, subject, sender, or date. Observing this summary instead of
    /// `selectedHeader` avoids rebuilding menus and toolbars on every
    /// arrow-key step between messages with matching flags in the same folder.
    public struct SelectedHeaderCommandSummary: Equatable, Sendable {
        public let folderID: Folder.ID
        public let isRead: Bool
        public let isFlagged: Bool
        /// True for a draft without a server copy, which cannot be archived, moved or reported.
        public let isOnlyOnThisDevice: Bool

        public init(folderID: Folder.ID, isRead: Bool, isFlagged: Bool, isOnlyOnThisDevice: Bool = false) {
            self.folderID = folderID
            self.isRead = isRead
            self.isFlagged = isFlagged
            self.isOnlyOnThisDevice = isOnlyOnThisDevice
        }
    }

    /// Cached lookup of the currently selected message's header. Stored rather
    /// than computed from `currentFolderHeaders` so appending scroll pages in
    /// `loadMore()` never invalidates the reader pane, toolbar, or AI Sidebar.
    public private(set) var selectedHeader: MessageHeader?

    /// Presence of `selectedHeader`, flipping only on `nil <-> non-nil`
    /// transitions so the reader toolbar does not rebuild on selection steps (#269).
    public private(set) var hasSelectedHeader = false

    /// Command-state summary derived from `selectedHeader`; updates only when
    /// presence, folder, read state, or flag state actually changes.
    public private(set) var selectedHeaderCommandSummary: SelectedHeaderCommandSummary?

    /// Loaded headers sharing the currently selected message's thread, sorted
    /// oldest → newest. Stored rather than derived from `currentFolderHeaders`
    /// in the reader view body so unrelated header mutations and scroll
    /// pagination never invalidate the reading pane (#269).
    public private(set) var selectedThreadHeaders: [MessageHeader] = []

    private func syncSelectedHeader() {
        // Automatic inbox selection already points at the first row. Defer the
        // full ID index until navigation or page deduplication actually needs it.
        let next: MessageHeader? = if let first = currentFolderHeaders.first, first.id == selectedMessageID {
            first
        } else if let id = selectedMessageID, let index = currentFolderIndex(of: id) {
            currentFolderHeaders[index]
        } else {
            nil
        }
        if selectedHeader != next {
            selectedHeader = next
        }
        let nextHasHeader = next != nil
        if hasSelectedHeader != nextHasHeader {
            hasSelectedHeader = nextHasHeader
        }
        let nextSummary = next.map {
            SelectedHeaderCommandSummary(
                folderID: $0.folderID,
                isRead: $0.isRead,
                isFlagged: $0.isFlagged,
                isOnlyOnThisDevice: $0.isOnlyOnThisDevice
            )
        }
        if selectedHeaderCommandSummary != nextSummary {
            selectedHeaderCommandSummary = nextSummary
        }
        if !isUpdatingUnrelatedThreadMetadata {
            let nextThread: [MessageHeader] = if let next {
                currentThreadHeaders(for: next.threadID)
            } else {
                []
            }
            if selectedThreadHeaders != nextThread {
                selectedThreadHeaders = nextThread
            }
        }
    }

    /// The virtual collection being browsed while the reader targets a physical source.
    public private(set) var selectedCollectionFolderID: Folder.ID?

    /// The physical folder the user was browsing before opening a cross-account
    /// search result, kept so narrowing scope or clearing search returns there
    /// cleanly (#296, ADR-0041).
    public private(set) var searchOriginSourceFolderID: SourceFolderID?

    var browsingFolderID: Folder.ID? {
        selectedCollectionFolderID ?? (selectedSourceID == nil ? selectedFolderID : nil)
    }

    public var selectedSourceFolderID: SourceFolderID? {
        guard let selectedSourceID, let selectedFolderID else { return nil }
        return SourceFolderID(sourceID: selectedSourceID, folderID: selectedFolderID)
    }

    /// The physical folder being browsed in the sidebar — prefers the saved
    /// cross-account search origin while viewing a result from another account.
    var browsingSourceFolderID: SourceFolderID? {
        searchOriginSourceFolderID ?? selectedSourceFolderID
    }

    public var isUnifiedInboxSelected: Bool {
        browsingFolderID == Self.unifiedInboxFolderID
    }

    public var isFlaggedSmartViewSelected: Bool {
        browsingFolderID == Self.flaggedSmartViewFolderID
    }

    /// A profile overview, distinct from the smart view that filters mail by date.
    var isHomeSelected: Bool { browsingFolderID == Self.homeFolderID }

    func selectHome() {
        searchText = ""
        selectSmartView(folderID: Self.homeFolderID)
    }

    public var isTodaySmartViewSelected: Bool {
        browsingFolderID == Self.todaySmartViewFolderID
    }

    public var isSnoozedSmartViewSelected: Bool {
        browsingFolderID == Self.snoozedSmartViewFolderID
    }

    public var isDoneSmartViewSelected: Bool {
        browsingFolderID == Self.doneSmartViewFolderID
    }

    public var isVIPSmartViewSelected: Bool {
        browsingFolderID == Self.vipSmartViewFolderID
    }

    public var isSubscriptionsSelected: Bool {
        browsingFolderID == Self.subscriptionsSmartViewFolderID
    }

    /// Whether the cache-backed Waiting smart view is selected.
    public var isWaitingSmartViewSelected: Bool {
        browsingFolderID == Self.waitingSmartViewFolderID
    }

    public var isAllAttachmentsSelected: Bool {
        browsingFolderID == Self.allAttachmentsSmartViewFolderID
    }

    /// Concrete mailbox source preserved when opening the sidebar Assistant
    /// destination so `MailboxChatController`'s `.account` scope stays bound to
    /// a real mailbox (#294).
    public var assistantSourceID: MailSourceID?

    /// True when the full-pane Assistant sidebar destination is selected (#294).
    public var isAssistantSelected: Bool {
        browsingFolderID == Self.assistantDestinationFolderID
    }

    public var selectedSavedSearchID: SmartMailbox.ID? {
        guard let folderID = browsingFolderID,
              folderID.hasPrefix(Self.savedSearchFolderIDPrefix)
        else { return nil }
        return String(folderID.dropFirst(Self.savedSearchFolderIDPrefix.count))
    }

    public func isSavedSearchSelected(id: SmartMailbox.ID) -> Bool {
        selectedSavedSearchID == id
    }

    public var isSmartViewSelected: Bool {
        isTodaySmartViewSelected
            || isFlaggedSmartViewSelected
            || isSnoozedSmartViewSelected
            || isDoneSmartViewSelected
            || isVIPSmartViewSelected
            || isWaitingSmartViewSelected
    }

    /// Whether the selected destination does not belong to one mailbox.
    /// Reloading mailboxes or switching profile must leave it open. The unified
    /// inbox is separate, because a profile with one mailbox has none.
    var isMailboxIndependentDestinationSelected: Bool {
        isSmartViewSelected
            || isHomeSelected
            || isAllAttachmentsSelected
            || isSubscriptionsSelected
            || isAssistantSelected
            || selectedSavedSearchID != nil
    }

    public func selectUnifiedInbox() {
        selectedCollectionFolderID = nil
        searchOriginSourceFolderID = nil
        searchFieldScope = .all
        searchAllMailboxes = true
        selectedSourceID = nil
        selectedFolderID = Self.unifiedInboxFolderID
        selectedMessageID = nil
        readerExpansionSelectionID = nil
        currentFolderHeaders = []
        isAwaitingFolderHeaders = true
        endSelection()
        mailboxFilter = .none
    }

    /// Restores Unified Inbox (All Inboxes) along with any source-owned reader
    /// selection captured before entering a full-pane mode such as Triage (#293).
    ///
    /// Preserves `selectedCollectionFolderID` whenever a source-owned message
    /// was open so `browsingFolderID` continues to resolve to All Inboxes rather
    /// than falling through to a physical folder.
    public func restoreUnifiedInbox(
        sourceID: MailSourceID?,
        folderID: Folder.ID?,
        messageID: MessageHeader.ID?
    ) {
        selectUnifiedInbox()
        guard let sourceID else {
            selectedMessageID = messageID
            return
        }
        selectedCollectionFolderID = Self.unifiedInboxFolderID
        selectedSourceID = sourceID
        selectedFolderID = folderID ?? Self.unifiedInboxFolderID
        selectedMessageID = messageID
    }

    public func selectFlaggedSmartView() {
        selectSmartView(folderID: Self.flaggedSmartViewFolderID)
    }

    /// Selects the built-in view for messages received today.
    public func selectTodaySmartView() {
        selectSmartView(folderID: Self.todaySmartViewFolderID)
    }

    public func selectSnoozedSmartView() {
        selectSmartView(folderID: Self.snoozedSmartViewFolderID)
    }

    public func selectDoneSmartView() {
        selectSmartView(folderID: Self.doneSmartViewFolderID)
    }

    /// Selects the built-in view for messages from locally configured VIP senders.
    public func selectVIPSmartView() {
        selectSmartView(folderID: Self.vipSmartViewFolderID)
    }

    /// Selects the built-in Subscriptions smart view (#295).
    public func selectSubscriptionsSmartView() {
        selectSmartView(folderID: Self.subscriptionsSmartViewFolderID)
    }

    /// Selects the built-in view for active no-reply follow-ups.
    public func selectWaitingSmartView() {
        selectSmartView(folderID: Self.waitingSmartViewFolderID)
    }

    public func selectAllAttachmentsSmartView() {
        selectSmartView(folderID: Self.allAttachmentsSmartViewFolderID)
    }

    /// Message selected immediately prior to opening the full-pane Assistant destination,
    /// preserved so phrases like "this sender" or "this thread" stay grounded after navigation.
    public private(set) var assistantAnchorHeader: MessageHeader?

    /// Selects the full-pane Assistant destination in the sidebar while
    /// preserving a concrete mailbox source and the currently selected message context (#294).
    public func selectAssistantDestination(preserving sourceID: MailSourceID? = nil) {
        assistantSourceID = sourceID ?? selectedSourceID ?? assistantSourceID
        if !isAssistantSelected {
            assistantAnchorHeader = selectedHeader
        }
        selectSmartView(folderID: Self.assistantDestinationFolderID)
    }

    public func selectSavedSearch(id: SmartMailbox.ID) {
        selectSmartView(folderID: Self.savedSearchFolderIDPrefix + id)
    }

    /// Opens a sender-scoped search and forces it to stay local-only so the
    /// sender panel never triggers a network lookup.
    public func showAllMailFromSender(_ email: String) {
        endSelection()
        presentedSheet = nil
        searchExecution = .cacheOnly
        hasUserSelectedSearchExecution = true
        searchText = "from: \(email)"
    }

    /// Ask the visible message list search field to take focus, replacing the
    /// Find shortcut that `.searchable` used to provide from the toolbar.
    public func requestSearchFocus() {
        cancelPendingMessageListFocusRequest()
        searchFocusRequestID += 1
    }

    // The smart view's own list seeds `mailboxFilter` from its saved query on
    // appearance; clearing here keeps a previous view's query from leaking
    // into the next list (and vice versa).
    func selectSmartView(folderID: Folder.ID) {
        if folderID != Self.assistantDestinationFolderID {
            assistantAnchorHeader = nil
        }
        selectedCollectionFolderID = nil
        searchOriginSourceFolderID = nil
        searchFieldScope = .all
        searchAllMailboxes = true
        selectedSourceID = nil
        selectedFolderID = folderID
        selectedMessageID = nil
        readerExpansionSelectionID = nil
        currentFolderHeaders = []
        isAwaitingFolderHeaders = folderID != Self.todaySmartViewFolderID && folderID != Self.homeFolderID
        endSelection()
        mailboxFilter = .none
    }

    /// Select a folder within a specific account/mailbox source.
    public func selectFolder(_ folderID: Folder.ID?, in sourceID: MailSourceID?) {
        assistantAnchorHeader = nil
        selectedCollectionFolderID = nil
        searchOriginSourceFolderID = nil
        searchFieldScope = .all
        searchAllMailboxes = true
        selectedSourceID = sourceID
        selectedFolderID = folderID
        selectedMessageID = nil
        readerExpansionSelectionID = nil
        currentFolderHeaders = []
        isAwaitingFolderHeaders = folderID != nil
        endSelection()
        mailboxFilter = .none
    }

    /// Clears a reader whose account left the profile without leaving the virtual collection.
    public func reconcileReaderSources(_ sourceIDs: Set<MailSourceID>) {
        if let origin = searchOriginSourceFolderID, !sourceIDs.contains(origin.sourceID) {
            searchOriginSourceFolderID = nil
        }
        if let assistantSourceID, !sourceIDs.contains(assistantSourceID) {
            self.assistantSourceID = nil
            assistantAnchorHeader = nil
        }
        guard let source = selectedSourceID, !sourceIDs.contains(source) else { return }
        if let origin = searchOriginSourceFolderID, sourceIDs.contains(origin.sourceID) {
            restoreSearchOriginIfNeeded()
            return
        }
        let collection = selectedCollectionFolderID
        selectedSourceID = nil
        selectedFolderID = collection
        selectedCollectionFolderID = nil
        selectedMessageID = nil
        readerExpansionSelectionID = nil
        currentFolderHeaders = []
        endSelection()
        mailboxFilter = .none
    }

    /// Selects a row from the visible list without changing its folder/search scope.
    public func selectMessage(
        _ header: MessageHeader,
        from headers: [MessageHeader],
        expandsSelectedMessage: Bool = true
    ) {
        restoredSelectionHeader = nil
        isAwaitingFolderHeaders = false
        if !headers.sharesRetainedBuffer(with: currentFolderHeaders) { currentFolderHeaders = headers }
        readerExpansionSelectionID = expandsSelectedMessage ? header.id : nil
        selectedMessageID = header.id
        endSelection()
    }

    /// Selects a source-owned message for the reader.
    public func selectMessage(
        _ header: MessageHeader,
        in sourceID: MailSourceID,
        headers: [MessageHeader],
        expandsSelectedMessage: Bool = true
    ) {
        restoredSelectionHeader = nil
        isAwaitingFolderHeaders = false
        if browsingFolderID == nil,
           searchOriginSourceFolderID == nil,
           !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           isCrossAccountSearchListActive
           || selectedSourceFolderID != SourceFolderID(sourceID: sourceID, folderID: header.folderID) {
            searchOriginSourceFolderID = selectedSourceFolderID
        }
        selectedCollectionFolderID = browsingFolderID
        selectedSourceID = sourceID
        selectedFolderID = header.folderID
        readerExpansionSelectionID = expandsSelectedMessage ? header.id : nil
        selectedMessageID = header.id
        if !headers.sharesRetainedBuffer(with: currentFolderHeaders) { currentFolderHeaders = headers }
        endSelection()
    }

    /// Reopens a confirmed restored message without depending on the next list page.
    func restoreMovedSelection(_ header: MessageHeader, in sourceID: MailSourceID?, headers: [MessageHeader]) {
        if let sourceID {
            selectMessage(header, in: sourceID, headers: headers)
        } else {
            selectMessage(header, from: headers)
        }
        restoredSelectionHeader = header
    }

    /// Navigates to a Spotlight or Apple Handoff message target while preserving or
    /// reloading the target header so the reading pane never lands empty.
    func openActivityMessage(
        folderID: Folder.ID,
        in sourceID: MailSourceID,
        messageID: MessageHeader.ID,
        resolvedHeader: MessageHeader?
    ) {
        let wasSameVisibleFolder = selectedSourceID == sourceID
            && selectedFolderID == folderID
            && selectedCollectionFolderID == nil
            && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && mailboxFilter == .none

        endSelection()
        searchText = ""
        presentedSheet = nil
        mailboxFilter = .none
        selectedCollectionFolderID = nil
        searchOriginSourceFolderID = nil

        if let resolvedHeader {
            if wasSameVisibleFolder, !currentFolderHeaders.isEmpty {
                var headers = currentFolderHeaders
                if !headers.contains(where: { $0.id == resolvedHeader.id }) {
                    headers.append(resolvedHeader)
                }
                restoreMovedSelection(resolvedHeader, in: sourceID, headers: headers)
            } else {
                restoreMovedSelection(resolvedHeader, in: sourceID, headers: [resolvedHeader])
                requestReload()
            }
            return
        }

        selectFolder(folderID, in: sourceID)
        selectedMessageID = messageID
        if wasSameVisibleFolder {
            requestReload()
        }
    }

    /// Opens a message selected from the right-hand Sender / Mailbox Chat sidebar
    /// without wiping already-loaded headers for the visible folder or leaving the
    /// reading pane empty while a folder reloads.
    func openContextMessage(
        folderID: Folder.ID,
        in sourceID: MailSourceID?,
        messageID: MessageHeader.ID,
        resolvedHeader: MessageHeader?
    ) {
        let isUnfiltered = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && mailboxFilter == .none

        // If the user is browsing a virtual collection (e.g. All Inboxes) and the
        // clicked message is already loaded in the current source's header buffer,
        // switch directly without leaving the collection.
        if let resolvedHeader,
           let sourceID,
           selectedCollectionFolderID != nil,
           isUnfiltered,
           selectedSourceID == sourceID,
           selectedFolderID == folderID,
           currentFolderHeaders.contains(where: { $0.id == resolvedHeader.id }) {
            endSelection()
            presentedSheet = nil
            restoreMovedSelection(resolvedHeader, in: sourceID, headers: currentFolderHeaders)
            return
        }

        let wasSameVisibleFolder = selectedSourceID == sourceID
            && selectedFolderID == folderID
            && selectedCollectionFolderID == nil
            && isUnfiltered

        endSelection()
        searchText = ""
        presentedSheet = nil
        mailboxFilter = .none
        selectedCollectionFolderID = nil
        searchOriginSourceFolderID = nil

        if let resolvedHeader {
            if wasSameVisibleFolder, !currentFolderHeaders.isEmpty {
                var headers = currentFolderHeaders
                if !headers.contains(where: { $0.id == resolvedHeader.id }) {
                    headers.append(resolvedHeader)
                }
                restoreMovedSelection(resolvedHeader, in: sourceID, headers: headers)
            } else {
                selectedSourceID = sourceID
                selectedFolderID = folderID
                restoreMovedSelection(resolvedHeader, in: sourceID, headers: [resolvedHeader])
                requestReload()
            }
            return
        }

        selectFolder(folderID, in: sourceID)
        selectedMessageID = messageID
        if wasSameVisibleFolder {
            requestReload()
        }
    }

    /// Mutate a header in `currentFolderHeaders` in place. Used by
    /// optimistic updates (mark read, toggle flag) so the list
    /// reflects the change without re-fetching.
    public func updateHeader(id: MessageHeader.ID, _ mutate: (inout MessageHeader) -> Void) {
        updateHeaders(ids: [id], mutate)
    }

    /// Publishes a batch once and reuses the position index when the IDs stay the same.
    func updateHeaders(ids: Set<MessageHeader.ID>, _ mutate: (inout MessageHeader) -> Void) {
        guard !ids.isEmpty else { return }
        var updated = currentFolderHeaders
        var changed = false
        var preservesIDs = true
        var preservesThreadIDs = true
        let activeThreadID = selectedHeader?.threadID
        var touchedActiveThread = false
        for id in ids {
            guard let index = currentFolderIndex(of: id) else { continue }
            // The list may echo the reader's optimistic mark-read. Avoid copying the whole
            // folder and publishing a second observation when the value already matches.
            var header = updated[index]
            let previousThreadID = header.threadID
            mutate(&header)
            if restoredSelectionHeader?.id == id { restoredSelectionHeader = header }
            guard header != updated[index] else { continue }
            updated[index] = header
            changed = true
            if header.id != id { preservesIDs = false }
            if header.threadID != previousThreadID { preservesThreadIDs = false }
            if let activeThreadID, previousThreadID == activeThreadID || header.threadID == activeThreadID {
                touchedActiveThread = true
            }
        }
        guard changed else { return }
        isUpdatingHeaderMetadata = preservesIDs
        isUpdatingHeaderMetadataPreservingThreads = preservesIDs && preservesThreadIDs
        isUpdatingUnrelatedThreadMetadata = preservesIDs && !touchedActiveThread
        defer {
            isUpdatingHeaderMetadata = false
            isUpdatingHeaderMetadataPreservingThreads = false
            isUpdatingUnrelatedThreadMetadata = false
        }
        currentFolderHeaders = updated
    }

    /// Applies an optimistic update only to the reader's owning source.
    public func updateHeader(id: MessageHeader.ID, sourceID: MailSourceID, _ mutate: (inout MessageHeader) -> Void) {
        guard selectedSourceID == sourceID else { return }
        updateHeader(id: id, mutate)
    }

    /// Replace the loaded headers after a backend reload while keeping
    /// the current selection valid. If the selected message vanished,
    /// choose the row below it, or the last row when it was at the bottom.
    /// - Parameter startsAtTop: Choose the first header instead, for a new list such as search results.
    public func replaceCurrentFolderHeaders(
        _ headers: [MessageHeader],
        selectFirstIfNeeded: Bool = false,
        startsAtTop: Bool = false
    ) {
        isAwaitingFolderHeaders = false
        let previousHeaders = currentFolderHeaders
        let selectedIndex = selectedMessageID.flatMap { currentFolderIndex(of: $0) }
        currentFolderHeaders = headers
        if let restored = restoredSelectionHeader, restored.id == selectedMessageID {
            if !headers.contains(where: { $0.id == restored.id }) {
                currentFolderHeaders.append(restored)
                return
            }
            restoredSelectionHeader = nil
        }
        guard let selected = selectedMessageID else {
            if selectFirstIfNeeded {
                selectedMessageID = headers.first?.id
            }
            return
        }
        if currentFolderIndex(of: selected) != nil { return }
        if let selectedIndex {
            selectedMessageID = startsAtTop
                ? headers.first?.id
                : inheritedSelection(at: selectedIndex, in: previousHeaders, remaining: Set(headers.map(\.id)))
                ?? headers[safe: selectedIndex]?.id ?? headers.last?.id
        } else {
            selectedMessageID = nil
        }
    }

    /// Remove headers in place (e.g. after move or delete).
    public func removeHeaders(ids: Set<MessageHeader.ID>) {
        if let restored = restoredSelectionHeader, ids.contains(restored.id) { restoredSelectionHeader = nil }
        let selectedRemovalIndex = selectedMessageID.flatMap { selected in
            ids.contains(selected)
                ? currentFolderHeaders.firstIndex(where: { $0.id == selected })
                : nil
        }

        let previousHeaders = currentFolderHeaders
        currentFolderHeaders.removeAll { ids.contains($0.id) }
        if let selectedRemovalIndex {
            selectedMessageID = inheritedSelection(
                at: selectedRemovalIndex, in: previousHeaders, remaining: Set(currentFolderHeaders.map(\.id))
            )
        }
    }

    /// The message that takes over when the one at `index` leaves the list: the row below it, or the last row
    /// when nothing is below. Resolving by surviving ID avoids an off-by-one when the same batch also removes
    /// rows before the selection.
    ///
    /// Headers are sorted by date, so an older message can follow the removed one while its conversation stands
    /// higher up in the list. Choosing it would move the highlight up, so such messages are passed over.
    private func inheritedSelection(
        at index: Int, in headers: [MessageHeader], remaining: Set<MessageHeader.ID>
    ) -> MessageHeader.ID? {
        var rowsAbove: [MessageHeader] = []
        var threadsAbove: Set<String> = []
        for header in headers[..<index] where remaining.contains(header.id) {
            if !listGroupsConversations || threadsAbove.insert(header.threadID).inserted { rowsAbove.append(header) }
        }
        // The rest of the removed message's own conversation is still a good place to go.
        threadsAbove.remove(headers[index].threadID)
        let below = headers[index...].first { remaining.contains($0.id) && !threadsAbove.contains($0.threadID) }
        return (below ?? rowsAbove.last)?.id
    }

    /// The loaded header before the selected one, or `nil` at the first
    /// message, with nothing selected, or when the selection is not loaded.
    public var previousHeaderID: MessageHeader.ID? {
        adjacentHeaderID(offset: -1)
    }

    /// The loaded header after the selected one, or `nil` at the last
    /// message, with nothing selected, or when the selection is not loaded.
    public var nextHeaderID: MessageHeader.ID? {
        adjacentHeaderID(offset: 1)
    }

    /// The loaded header with this ID, or `nil` when it is not loaded.
    func loadedHeader(_ id: MessageHeader.ID?) -> MessageHeader? {
        id.flatMap(currentFolderIndex(of:)).map { currentFolderHeaders[$0] }
    }

    private func adjacentHeaderID(offset: Int) -> MessageHeader.ID? {
        guard let selected = selectedMessageID,
              let index = currentFolderIndex(of: selected)
        else { return nil }
        return currentFolderHeaders[safe: index + offset]?.id
    }

    /// Move the reading-pane selection to the next loaded header. If
    /// nothing is selected yet, start at the first loaded header.
    public func selectNextHeader() {
        stepSelection(by: 1)
    }

    /// Move back one loaded header, starting at the first when nothing is selected.
    public func selectPreviousHeader() {
        stepSelection(by: -1)
    }

    private func stepSelection(by offset: Int) {
        let target: MessageHeader.ID?
        if let selectedMessageID, let index = currentFolderIndex(of: selectedMessageID) {
            guard let next = currentFolderHeaders[safe: index + offset] else { return }
            target = next.id
        } else {
            target = currentFolderHeaders.first?.id
        }
        if target != selectedMessageID {
            readerExpansionSelectionID = target
            selectedMessageID = target
        }
    }

    /// Selects a list row the arrow keys landed on, the way ↑ and ↓ always
    /// have: the reader opens that exact message, expanded.
    func selectKeyboardRow(_ id: MessageHeader.ID) {
        guard id != selectedMessageID else { return }
        readerExpansionSelectionID = id
        selectedMessageID = id
    }

    /// Ask the active message list to refetch the currently visible
    /// folder. Commands use this instead of reaching into list state.
    public func requestReload() {
        reloadRequestID += 1
    }

    /// Ask the active list to reload when a backend event touches the
    /// folder the user is currently viewing.
    public func requestReloadIfVisibleFolderChanged(_ event: MailEvent) {
        let changedFolderID: Folder.ID?
        switch event {
        case .folderRefreshed(let folderID),
             .messagesAdded(let folderID, _),
             .messagesRemoved(let folderID, _),
             .messagesUpdated(let folderID, _):
            changedFolderID = folderID
            #if os(macOS)
            SenderContextFreshness.shared.mailDidChange()
            #endif
        case .accountConnected,
             .accountDisconnected,
             .draftKeptSeparately,
             .mailboxChanged,
             .syncProgress,
             .outboxChanged:
            changedFolderID = nil
        }

        if let changedFolderID, changedFolderID == selectedFolderID {
            requestReload()
        }
    }

    /// Records a locally initiated read-flag update so its backend
    /// `.messagesUpdated` echo can be suppressed without triggering a redundant
    /// full-folder reload, propagates the read value to mounted lists, and
    /// publishes any incremental unread-count delta.
    func recordLocalReadChange(
        folderID: Folder.ID,
        sourceID: MailSourceID?,
        messageIDs: [MessageHeader.ID],
        isRead: Bool? = nil,
        unreadDelta: Int,
        now: ContinuousClock.Instant = .now
    ) {
        pruneExpiredLocalReadEchoes(now: now)
        if !messageIDs.isEmpty {
            if pendingLocalReadEchoes.count >= Self.maxLocalReadEchoes {
                pendingLocalReadEchoes.removeFirst()
            }
            pendingLocalReadEchoes.append(LocalReadEcho(
                accountID: sourceID?.accountID,
                folderID: folderID,
                messageIDs: Set(messageIDs),
                recordedAt: now
            ))
            if let isRead {
                localReadMutationSequence &+= 1
                lastLocalReadStateMutation = LocalReadStateMutation(
                    sequence: localReadMutationSequence,
                    sourceID: sourceID,
                    folderID: folderID,
                    messageIDs: messageIDs,
                    isRead: isRead
                )
            }
        }
        if unreadDelta != 0 {
            localUnreadDeltaSequence &+= 1
            lastLocalUnreadCountDelta = LocalUnreadCountDelta(
                sequence: localUnreadDeltaSequence,
                sourceID: sourceID,
                folderID: folderID,
                delta: unreadDelta
            )
        }
    }

    /// Returns `true` and consumes the matching local read record when `event`
    /// is purely the `.messagesUpdated` echo of a recent local read mutation.
    func consumeMatchingLocalReadEcho(
        for event: MailEvent,
        accountID: String? = nil,
        now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard case .messagesUpdated(let folderID, let messageIDs) = event,
              !messageIDs.isEmpty
        else { return false }
        pruneExpiredLocalReadEchoes(now: now)
        let incoming = Set(messageIDs)
        guard let index = pendingLocalReadEchoes.firstIndex(where: { echo in
            let accountMatches = echo.accountID == nil || accountID == nil || echo.accountID == accountID
            return accountMatches && echo.folderID == folderID && incoming.isSubset(of: echo.messageIDs)
        }) else {
            return false
        }
        pendingLocalReadEchoes[index].messageIDs.subtract(incoming)
        if pendingLocalReadEchoes[index].messageIDs.isEmpty {
            pendingLocalReadEchoes.remove(at: index)
        }
        return true
    }

    private func pruneExpiredLocalReadEchoes(now: ContinuousClock.Instant) {
        pendingLocalReadEchoes.removeAll { echo in
            echo.recordedAt + Self.localReadEchoWindow <= now
        }
    }

    /// Clear state tied to the active mailbox before rebuilding the
    /// folder/message surface for a newly selected mailbox.
    public func resetForMailboxSwitch() {
        selectedCollectionFolderID = nil
        searchOriginSourceFolderID = nil
        searchFieldScope = .all
        searchAllMailboxes = true
        selectedSourceID = nil
        selectedFolderID = nil
        selectedMessageID = nil
        currentFolderHeaders = []
        isAwaitingFolderHeaders = false
        endSelection()
    }

    /// Open compose for a new outgoing message.
    public func presentNewMessage() {
        guard canPresentCompose else { return }
        composeReplyTo = nil
        composeReplyMode = .sender
        composeForwardOf = nil
        composeSourceID = nil
        composePrefill = nil
        composeDraft = nil
        presentCompose()
    }

    /// Open compose with prefilled content from an external source.
    public func presentNewMessage(prefill: ComposePrefill, sourceID: MailSourceID? = nil) {
        guard canPresentCompose else { return }
        composeReplyTo = nil
        composeReplyMode = .sender
        composeForwardOf = nil
        composeSourceID = sourceID
        composePrefill = prefill
        composeDraft = nil
        presentCompose()
    }

    /// Open compose as a reply to the selected message.
    public func presentReply(
        to header: MessageHeader,
        sourceID: MailSourceID? = nil,
        prefillBodyText: String? = nil,
        quickReplyAlias: ServerAlias? = nil,
        quickReplyRecipients: [String] = []
    ) {
        guard canPresentCompose else { return }
        composeReplyTo = header
        composeReplyMode = .sender
        composeForwardOf = nil
        composeSourceID = sourceID
        composePrefill = .quickReply(text: prefillBodyText, alias: quickReplyAlias, recipients: quickReplyRecipients)
        composeDraft = nil
        presentCompose()
    }

    /// Open compose as a reply-all to the selected message.
    public func presentReplyAll(to header: MessageHeader, sourceID: MailSourceID? = nil) {
        guard canPresentCompose else { return }
        composeReplyTo = header
        composeReplyMode = .all
        composeForwardOf = nil
        composeSourceID = sourceID
        composePrefill = nil
        composeDraft = nil
        presentCompose()
    }

    /// Open compose as a forward of the selected message.
    public func presentForward(of header: MessageHeader, sourceID: MailSourceID? = nil) {
        guard canPresentCompose else { return }
        composeForwardOf = header
        composeReplyTo = nil
        composeReplyMode = .sender
        composeSourceID = sourceID
        composePrefill = nil
        composeDraft = nil
        presentCompose()
    }

    /// Re-open an existing draft for editing, e.g. when the user activates
    /// a message inside the Drafts folder.
    public func presentDraft(
        _ draft: Draft,
        sourceID: MailSourceID? = nil,
        attachments: [MIMEMessageAttachment] = [],
        isServerSourced: Bool = false
    ) {
        guard canPresentCompose else { return }
        composeReplyTo = nil
        composeReplyMode = .sender
        composeForwardOf = nil
        composeSourceID = sourceID
        composePrefill = nil
        composeDraft = draft
        composeDraftAttachments = attachments
        composeDraftIsServerSourced = isServerSourced
        presentCompose()
    }

    /// Docks a reply to `header` under the reader. Does nothing while a sheet
    /// or another docked reply is open, like the compose sheet.
    public func presentInlineReply(
        to header: MessageHeader,
        sourceID: MailSourceID?,
        quotedMessageSourceID: MailSourceID? = nil,
        prefillBodyText: String?,
        quickReplyAlias: ServerAlias? = nil,
        quickReplyRecipients: [String] = []
    ) {
        guard canPresentCompose else { return }
        composePresentationID += 1
        inlineReply = InlineReplyContext(
            replyTo: header,
            sourceID: sourceID,
            quotedMessageSourceID: quotedMessageSourceID ?? sourceID,
            prefill: .quickReply(text: prefillBodyText, alias: quickReplyAlias, recipients: quickReplyRecipients),
            presentationID: composePresentationID
        )
    }

    /// Closes the docked reply. The composer has already saved or discarded
    /// its Draft through its own close path.
    public func dismissInlineReply() {
        inlineReply = nil
    }

    private func presentCompose() {
        composePresentationID += 1
        presentedSheet = .compose
    }

    /// One composer at a time: a sheet or a docked reply.
    private var canPresentCompose: Bool {
        presentedSheet == nil && inlineReply == nil
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// What a docked reply was opened for (#302). Fixed for the reply's lifetime.
public struct InlineReplyContext: Equatable, Sendable {
    /// The message being answered.
    public let replyTo: MessageHeader
    /// The source the reply is sent from (may differ from `quotedMessageSourceID`
    /// when recipient matching selects another configured account).
    public let sourceID: MailSourceID?
    /// The source that owns `replyTo` for original-body quote retrieval.
    public let quotedMessageSourceID: MailSourceID?
    /// Text carried over from the quick reply field.
    public let prefill: ComposePrefill?
    /// The `composePresentationID` this reply was opened with.
    public let presentationID: Int
}
