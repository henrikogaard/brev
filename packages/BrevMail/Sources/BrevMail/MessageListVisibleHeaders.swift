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
import Foundation

extension Array {
    /// Whether both arrays share the same backing buffer — an O(1) identity
    /// check. A copy shares the buffer and a mutation reallocates, so matching
    /// addresses imply identical contents. Sound only when the caller retains
    /// `other` for the lifetime of the comparison result — otherwise the freed
    /// buffer's address could be recycled by an unrelated allocation.
    func sharesRetainedBuffer(with other: [Element]) -> Bool {
        withUnsafeBufferPointer { lhs in
            other.withUnsafeBufferPointer { rhs in
                lhs.baseAddress == rhs.baseAddress && lhs.count == rhs.count
            }
        }
    }
}

/// Reuses the folder-list projection across selection and other unrelated
/// SwiftUI invalidations. The key includes every input that changes filtering,
/// sorting, thread grouping, or date-section visibility. The header array is
/// matched by buffer identity on the hot path. Only a new buffer with a stable
/// key and count needs comparison for a possible preview-only update.
final class MessageListPresentationSnapshotCache {
    struct Key: Equatable {
        let groupByThread: Bool
        let pinnedMessageIDs: Set<MessageHeader.ID>
        let mailboxFilter: MailboxFilterQuery
        let workflowSourceID: MailSourceID
        let workflowVisibilityMode: LocalMessageWorkflowVisibilityMode
        let workflowState: LocalMessageWorkflowState
        let sourceID: MailSourceID?
        var snoozeWakePromotionEligible = false
        let activeInboxCategory: InboxCategory
        var showsPeopleUpdatesBar = false
        var activePeopleUpdatesTab: InboxSplitTab = .all
        var peopleUpdatesSignalsRevision = 0
        let inboxClassificationModeRaw: String
        let inboxCategoryOverrideRevision: Int
        let mailboxSortOrder: MailboxSortOrder
        let groupByDate: Bool
        var collapsedDateSectionIDs: Set<MessageListDateSection.ID>
        let temporalInvalidationKey: MailboxListTemporalInvalidationKey
        let calendarDay: Date
        let calendarIdentifier: Calendar.Identifier
        let calendarTimeZoneIdentifier: String
        let localeIdentifier: String
        let supportsThreadGrouping: Bool
    }

    private var key: Key?
    /// Retained so the buffer-identity check stays sound: a stored array's
    /// backing storage cannot be freed and reallocated while we hold it.
    private var headers: [MessageHeader]?
    private var value: MessageListPresentationSnapshot?

    func snapshot(
        for key: Key,
        headers: [MessageHeader],
        build: () -> MessageListPresentationSnapshot
    ) -> MessageListPresentationSnapshot {
        if self.key == key, let stored = self.headers, let snapshot = value {
            if headers.sharesRetainedBuffer(with: stored) { return snapshot }
            if let patched = patchPreviews(key, from: stored, to: headers, snapshot: snapshot) {
                self.headers = headers
                value = patched
                return patched
            }
        }
        // Disclosure changes visibility, never membership, ordering or thread buckets.
        if var previous = self.key, let stored = self.headers, headers.sharesRetainedBuffer(with: stored),
           var snapshot = value, previous.collapsedDateSectionIDs != key.collapsedDateSectionIDs {
            previous.collapsedDateSectionIDs = key.collapsedDateSectionIDs
            if previous == key {
                snapshot.applyDisclosure(key.collapsedDateSectionIDs, source: headers,
                                         threaded: key.groupByThread && key.supportsThreadGrouping)
                self.key = key
                value = snapshot
                return snapshot
            }
        }
        let value = build()
        self.key = key
        self.headers = headers
        self.value = value
        return value
    }

    /// Preview text can affect classification. A scoped inbox, a reordered page or
    /// any other field change must run the complete projection.
    private func patchPreviews(
        _ key: Key, from old: [MessageHeader], to new: [MessageHeader], snapshot: MessageListPresentationSnapshot
    ) -> MessageListPresentationSnapshot? {
        guard old.count == new.count, key.activeInboxCategory == .all,
              !key.showsPeopleUpdatesBar || key.activePeopleUpdatesTab == .all else { return nil }
        var changes: [MessageHeader.ID: MessageHeader] = [:]
        for index in new.indices where old[index] != new[index] {
            var previous = old[index]
            previous.snippet = new[index].snippet
            guard previous == new[index] else { return nil }
            changes[previous.id] = previous
        }
        guard !changes.isEmpty else { return snapshot }
        // A patch is keyed by message ID. Duplicate IDs need the normal first-wins rebuild.
        guard new.lazy.filter({ changes[$0.id] != nil }).count == changes.count else { return nil }
        return snapshot.updatingMetadataInPlace(updatedByID: changes, unreadDelta: 0, updatedSource: new)
    }

    /// Patches read/flag metadata in place without re-sorting, re-grouping
    /// threads, or recomputing date sections when active filters and sort
    /// order do not depend on read or flag state.
    func patchMetadataInPlace(
        ids: Set<MessageHeader.ID>,
        previousHeaders: [MessageHeader],
        newHeaders: [MessageHeader]
    ) {
        guard !ids.isEmpty,
              let key,
              let currentHeaders = headers,
              let currentValue = value,
              currentHeaders.sharesRetainedBuffer(with: previousHeaders),
              currentHeaders.count == newHeaders.count,
              !key.mailboxFilter.activeFilters.contains(.unread),
              !key.mailboxFilter.activeFilters.contains(.flagged),
              key.mailboxSortOrder != .unreadFirst,
              key.mailboxSortOrder != .flaggedFirst
        else { return }

        var unreadDelta = 0
        var updatedByID: [MessageHeader.ID: MessageHeader] = [:]
        updatedByID.reserveCapacity(ids.count)
        for index in currentHeaders.indices where ids.contains(currentHeaders[index].id) {
            let header = currentHeaders[index]
            let copy = newHeaders[index]
            // Only patch in place when structural grouping/sorting keys are unchanged.
            guard copy.id == header.id,
                  copy.date == header.date,
                  copy.threadID == header.threadID,
                  copy.folderID == header.folderID
            else { return }
            if header.isRead != copy.isRead {
                unreadDelta += copy.isRead ? -1 : 1
            }
            updatedByID[header.id] = copy
        }
        guard !updatedByID.isEmpty else { return }

        headers = newHeaders
        value = currentValue.updatingMetadataInPlace(
            updatedByID: updatedByID,
            unreadDelta: unreadDelta,
            updatedSource: newHeaders
        )
    }

    /// Reuses the existing sort, grouping and sections when an older
    /// pagination batch (`loadMore`) appends strictly older rows under standard
    /// newest-first unfiltered browsing. Leaves the cache untouched on any
    /// non-trivial condition so the next `snapshot(...)` call runs a full build.
    @discardableResult
    func appendTailInPlace(
        previousHeaders: [MessageHeader],
        appended: [MessageHeader],
        newHeaders: [MessageHeader],
        calendar: Calendar,
        now: Date,
        workflowProjection: () -> LocalMessageWorkflowConversationProjection? = { nil }
    ) -> Bool {
        guard !appended.isEmpty,
              let key,
              let currentHeaders = headers,
              let currentValue = value,
              currentHeaders.sharesRetainedBuffer(with: previousHeaders),
              currentHeaders.count + appended.count == newHeaders.count,
              key.mailboxSortOrder == .newestFirst,
              key.mailboxFilter.activeFilters.isEmpty,
              key.mailboxFilter.senderEmail == nil,
              key.mailboxFilter.sourceIDs == nil,
              key.activeInboxCategory == .all,
              !key.showsPeopleUpdatesBar || key.activePeopleUpdatesTab == .all,
              Self.workflowLeavesPageAlone(key, appended: appended, loaded: newHeaders, projection: workflowProjection),
              calendar.startOfDay(for: now) == key.calendarDay,
              let extended = currentValue.appendingOlderTailPage(
                  appended,
                  previousHeaders: previousHeaders,
                  newHeaders: newHeaders,
                  groupByThread: key.groupByThread && key.supportsThreadGrouping,
                  pinnedMessageIDs: key.pinnedMessageIDs,
                  groupByDate: key.groupByDate,
                  collapsedDateSectionIDs: key.collapsedDateSectionIDs,
                  referenceDate: now,
                  calendar: calendar
              )
        else {
            return false
        }
        headers = newHeaders
        value = extended
        return true
    }

    /// Snoozed and done messages are hidden or moved, which only a full build handles. Saved
    /// entries are never pruned, so check whether they touch this page, not just that some exist.
    /// - Parameter projection: The snooze graph over `loaded`, read only when this mailbox has snoozes.
    private static func workflowLeavesPageAlone(
        _ key: Key,
        appended: [MessageHeader],
        loaded: [MessageHeader],
        projection: () -> LocalMessageWorkflowConversationProjection?
    ) -> Bool {
        let state = key.workflowState
        if state == .defaults { return true }
        guard key.workflowVisibilityMode == .active else { return false }
        let sourceID = key.workflowSourceID
        func id(_ header: MessageHeader) -> SourceMessageID {
            SourceMessageID(sourceID: sourceID, messageID: header.id)
        }
        let done = Set(state.doneMessages.lazy.map(\.messageID).filter { $0.sourceID == sourceID })
        if !done.isEmpty {
            // A reply to a conversation whose newest message is done has no visible row to join.
            let hidden = Set(loaded.lazy.filter { done.contains(id($0)) }.map(\.threadID))
            guard !appended.contains(where: { hidden.contains($0.threadID) }) else { return false }
        }
        guard state.snoozes.contains(where: { $0.messageID.sourceID == sourceID }) else { return true }
        // An older message can link two conversations, so every loaded row counts.
        guard let projection = projection() else { return false }
        return !loaded.contains { projection.snooze(for: id($0), header: $0) != nil }
    }
}

/// One source buffer backs every conversation, including singletons. Only
/// expanded conversations need to materialize an array of full headers.
struct MailThreadIndex<Row> {
    fileprivate var source: [Row]
    private var first: [String: Int] = [:]
    private var conversations: [String: [Int]] = [:]

    init(_ rows: [Row], key threadKey: (Row) -> String, date: (Row) -> Date) {
        source = rows
        first.reserveCapacity(rows.count)
        for index in rows.indices {
            let key = threadKey(rows[index])
            if let previous = first[key] {
                conversations[key, default: [previous]].append(index)
            } else {
                first[key] = index
            }
        }
        for key in conversations.keys {
            conversations[key]?.sort { date(rows[$0]) < date(rows[$1]) }
        }
    }

    /// The same conversations over edited rows whose IDs, dates and conversations are unchanged.
    func replacingSource(_ rows: [Row]) -> Self {
        var copy = self
        copy.source = rows
        return copy
    }

    var rows: [Row] { source }

    subscript(key: String) -> [Row]? {
        if let members = conversations[key] { return members.map { source[$0] } }
        return first[key].map { [source[$0]] }
    }

    func count(for key: String) -> Int {
        conversations[key]?.count ?? (first[key] == nil ? 0 : 1)
    }
}

typealias MessageListThreadIndex = MailThreadIndex<MessageHeader>

extension MailThreadIndex where Row == MessageHeader {
    init(_ headers: [MessageHeader]) {
        self.init(headers, key: \.threadID, date: \.date)
    }

    /// Check an incoming reply against offsets, without copying the entire
    /// conversation into a temporary header array for each reply on the page.
    fileprivate func existingThread(for row: MessageHeader) -> (newest: Date, duplicate: Bool)? {
        guard let firstIndex = first[row.threadID] else { return nil }
        guard let members = conversations[row.threadID], let newest = members.last else {
            return (source[firstIndex].date, source[firstIndex].id == row.id)
        }
        return (source[newest].date, members.contains { source[$0].id == row.id })
    }

    /// Only the new page can contribute a position. Keep equal dates stable.
    fileprivate mutating func insert(at index: Int) {
        let row = source[index]
        let key = row.threadID
        guard let previous = first[key] else {
            first[key] = index
            return
        }
        let position = conversations[key]?.firstIndex { source[$0].date > row.date }
            ?? (conversations[key]?.count ?? (source[previous].date > row.date ? 0 : 1))
        conversations[key, default: [previous]].insert(index, at: position)
    }
}

/// Fully derived data needed to render one folder's list.
struct MessageListPresentationSnapshot {
    let headers: [MessageHeader]
    /// Ungrouped headers matching the active filter/tab BEFORE thread-context
    /// expansion adds non-matching conversation siblings (#295).
    let filteredUngroupedHeaders: [MessageHeader]
    /// Per-message effective-date overrides (for example woken snoozes) for
    /// ungrouped projections such as the Updates sender-bundle tab (#297).
    let ungroupedDateOverrides: [MessageHeader.ID: Date]
    /// Ungrouped filtered reader/navigation context, derived once with the list projection.
    let navigationHeaders: [MessageHeader]
    private(set) var dateSections: [MessageListVisibleDateSection]
    /// Unread/pinned tallies over the *source* header list, not the visible
    /// projection. The folder-stats footer reads them every body evaluation;
    /// deriving them here keeps that O(n) pass inside the cached build.
    let unreadHeaderCount: Int
    let pinnedHeaderCount: Int
    /// All source headers grouped by thread, each bucket sorted oldest →
    /// newest. An expanded row reads its children from the bucket in
    /// O(thread size) instead of filtering the whole folder per render.
    let headersByThreadID: MessageListThreadIndex

    private let visibleIndexesByHeaderID: [MessageHeader.ID: Int]
    private var selectionProjection: MessageListSelectionProjection<MessageHeader.ID>
    private let sourceID: MailSourceID?

    init(
        headers: [MessageHeader],
        pinnedMessageIDs: Set<MessageHeader.ID>,
        groupByDate: Bool,
        collapsedDateSectionIDs: Set<MessageListDateSection.ID>,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        sourceHeaders: [MessageHeader]? = nil,
        filteredUngroupedHeaders: [MessageHeader]? = nil,
        navigationHeaders: [MessageHeader]? = nil,
        sourceID: MailSourceID? = nil,
        groupsThreads: Bool = false,
        dateOverrides: [MessageHeader.ID: Date] = [:],
        ungroupedDateOverrides: [MessageHeader.ID: Date]? = nil
    ) {
        self.headers = headers
        self.sourceID = sourceID
        self.filteredUngroupedHeaders = filteredUngroupedHeaders ?? headers
        self.ungroupedDateOverrides = ungroupedDateOverrides ?? dateOverrides
        self.navigationHeaders = navigationHeaders ?? headers
        let sourceHeaders = sourceHeaders ?? headers
        unreadHeaderCount = sourceHeaders.reduce(into: 0) { count, header in
            count += header.isRead ? 0 : 1
        }
        pinnedHeaderCount = pinnedMessageIDs.isEmpty ? 0 : sourceHeaders.reduce(into: 0) { count, header in
            count += pinnedMessageIDs.contains(header.id) ? 1 : 0
        }
        headersByThreadID = MessageListThreadIndex(sourceHeaders)
        visibleIndexesByHeaderID = Dictionary(
            headers.enumerated().map { ($0.element.id, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        dateSections = groupByDate
            ? MessageListSectionVisibility.sections(
                from: MessageListDateGrouping.sections(
                    for: headers,
                    pinnedIDs: pinnedMessageIDs,
                    referenceDate: referenceDate,
                    calendar: calendar,
                    dateOverrides: dateOverrides
                ),
                collapsedIDs: collapsedDateSectionIDs
            )
            : []
        selectionProjection = MessageListSelectionProjection(
            sourceRows: sourceHeaders,
            visibleRows: groupByDate && (!pinnedMessageIDs.isEmpty || !collapsedDateSectionIDs.isEmpty)
                ? dateSections.flatMap(\.visibleHeaders) : headers,
            id: { $0.id }, threadKey: { groupsThreads ? $0.threadID : nil }
        )
    }

    fileprivate mutating func applyDisclosure(_ collapsed: Set<String>, source: [MessageHeader], threaded: Bool) {
        guard !dateSections.isEmpty else { return }
        #if os(macOS)
        keyboard = KeyboardCache()
        #endif
        for index in dateSections.indices {
            dateSections[index].isCollapsed = collapsed.contains(dateSections[index].id)
        }
        selectionProjection = MessageListSelectionProjection(
            sourceRows: source, visibleRows: dateSections.flatMap(\.visibleHeaders),
            id: { $0.id }, threadKey: { threaded ? $0.threadID : nil }
        )
    }

    #if os(macOS)
    /// Retain only the current displayed order. A different page or date disclosure
    /// gets its own cache, while a read, flag or preview edit leaves row IDs intact.
    private final class KeyboardCache {
        var threaded = false
        var expanded = Set<String>()
        var model: MessageListThreadKeyboardModel<MessageHeader.ID>?
    }

    private var keyboard = KeyboardCache()

    @MainActor
    func keyboardModel(
        threaded: Bool, expandedThreadIDs: Set<String>
    ) -> MessageListThreadKeyboardModel<MessageHeader.ID> {
        let expanded = threaded ? expandedThreadIDs : []
        if let model = keyboard.model, keyboard.threaded == threaded, keyboard.expanded == expanded { return model }
        let model = MessageListThreadKeyboardModel<MessageHeader.ID>.flattened(
            parents: dateSections.isEmpty ? headers : dateSections.flatMap(\.visibleHeaders),
            expandedThreadKeys: expanded,
            id: \.id,
            threadKey: { threaded && headersByThreadID.count(for: $0.threadID) > 1 ? $0.threadID : nil },
            members: { headersByThreadID[$0] ?? [] }
        )
        keyboard.threaded = threaded
        keyboard.expanded = expanded
        keyboard.model = model
        return model
    }
    #endif

    func selectedRowID(
        selectedMessageID: MessageHeader.ID?, selectedSourceID: MailSourceID?,
        expandedThreadIDs: Set<String>
    ) -> MessageHeader.ID? {
        guard selectedSourceID == sourceID else { return nil }
        return selectionProjection.visibleID(for: selectedMessageID, expandedThreadIDs: expandedThreadIDs)
    }

    func visibleIndex(for headerID: MessageHeader.ID) -> Int? {
        visibleIndexesByHeaderID[headerID]
    }

    /// A collapsed row represents the selection visually, but shortcuts act on the reader's exact message.
    func shortcutTarget(messageID: MessageHeader.ID?, source: MailSourceID?) -> MessageHeader? {
        guard let messageID, let rowID = selectedRowID(selectedMessageID: messageID, selectedSourceID: source,
                                                       expandedThreadIDs: []),
            let index = visibleIndex(for: rowID) else { return nil }
        let row = headers[index]
        return row.id == messageID ? row : headersByThreadID[row.threadID]?.first { $0.id == messageID }
    }

    /// Returns a copy with matching headers patched in-place, preserving all
    /// existing ordering, thread buckets, date sections, and selection projections.
    func updatingMetadataInPlace(
        updatedByID: [MessageHeader.ID: MessageHeader],
        unreadDelta: Int,
        updatedSource: [MessageHeader]? = nil
    ) -> MessageListPresentationSnapshot {
        func patch(_ array: [MessageHeader]) -> [MessageHeader] {
            // The caller has already applied the mutation to the folder buffer.
            // Preserve its identity so the next page can append to one shared array.
            if let updatedSource, array.sharesRetainedBuffer(with: headersByThreadID.source) { return updatedSource }
            var copy = array
            for idx in copy.indices {
                if let replacement = updatedByID[copy[idx].id] {
                    copy[idx] = replacement
                }
            }
            return copy
        }

        let patchedHeaders = patch(headers)
        let patchedFiltered = filteredUngroupedHeaders.sharesRetainedBuffer(with: headers)
            ? patchedHeaders : patch(filteredUngroupedHeaders)
        let patchedNavigation = navigationHeaders.sharesRetainedBuffer(with: filteredUngroupedHeaders)
            ? patchedFiltered : patch(navigationHeaders)
        let patchedSections = dateSections.map { section -> MessageListVisibleDateSection in
            guard section.headers.contains(where: { updatedByID[$0.id] != nil }) else {
                return section
            }
            return MessageListVisibleDateSection(
                title: section.title,
                isCollapsed: section.isCollapsed,
                headers: patch(section.headers)
            )
        }
        var patchedThreads = headersByThreadID
        patchedThreads.source = headersByThreadID.source.sharesRetainedBuffer(with: filteredUngroupedHeaders)
            ? patchedFiltered : patch(headersByThreadID.source)
        var patched = MessageListPresentationSnapshot(
            headers: patchedHeaders,
            filteredUngroupedHeaders: patchedFiltered,
            ungroupedDateOverrides: ungroupedDateOverrides,
            navigationHeaders: patchedNavigation,
            dateSections: patchedSections,
            unreadHeaderCount: max(0, unreadHeaderCount + unreadDelta),
            pinnedHeaderCount: pinnedHeaderCount,
            headersByThreadID: patchedThreads,
            visibleIndexesByHeaderID: visibleIndexesByHeaderID,
            selectionProjection: selectionProjection,
            sourceID: sourceID
        )
        #if os(macOS)
        patched.keyboard = keyboard
        #endif
        return patched
    }

    /// Incrementally appends an older pagination slice,
    /// returning `nil` if any row could reorder existing rows or requires a full rebuild.
    fileprivate func appendingOlderTailPage(
        _ appended: [MessageHeader],
        previousHeaders: [MessageHeader],
        newHeaders: [MessageHeader],
        groupByThread: Bool,
        pinnedMessageIDs: Set<MessageHeader.ID>,
        groupByDate: Bool,
        collapsedDateSectionIDs: Set<MessageListDateSection.ID>,
        referenceDate: Date,
        calendar: Calendar
    ) -> MessageListPresentationSnapshot? {
        guard ungroupedDateOverrides.isEmpty else { return nil }
        var previousTail = headers.last
        var seenBatchIDs = Set<MessageHeader.ID>()
        seenBatchIDs.reserveCapacity(appended.count)

        var newVisibleParentRows: [MessageHeader] = []
        newVisibleParentRows.reserveCapacity(appended.count)
        var updatedThreads = headersByThreadID
        updatedThreads.source = newHeaders
        var addedUnreadCount = 0

        for (offset, row) in appended.enumerated() {
            guard !pinnedMessageIDs.contains(row.id),
                  seenBatchIDs.insert(row.id).inserted,
                  visibleIndexesByHeaderID[row.id] == nil
            else {
                return nil
            }
            if let existing = updatedThreads.existingThread(for: row) {
                guard !existing.duplicate else { return nil }
                if groupByThread {
                    // Older message joining an already-visible thread: valid in-place
                    // only when its date does not exceed the thread's newest message
                    // (which would otherwise promote the thread's sort position).
                    guard row.date <= existing.newest else { return nil }
                    updatedThreads.insert(at: previousHeaders.count + offset)
                    if !row.isRead { addedUnreadCount += 1 }
                    continue
                }
            }
            if let previousTail, MessageListSortPolicy.newestThenID(row, previousTail) { return nil }
            previousTail = row
            newVisibleParentRows.append(row)
            updatedThreads.insert(at: previousHeaders.count + offset)
            if !row.isRead { addedUnreadCount += 1 }
        }

        var extendedIndexes = visibleIndexesByHeaderID
        for (offset, row) in newVisibleParentRows.enumerated() {
            extendedIndexes[row.id] = headers.count + offset
        }

        // Keep the common unfiltered case on a single backing allocation.
        // Each separate append to an immutable snapshot would copy the entire folder.
        let extendedHeaders = headers.sharesRetainedBuffer(with: previousHeaders) && newVisibleParentRows.count == appended.count
            ? newHeaders : headers + newVisibleParentRows
        let extendedFiltered = filteredUngroupedHeaders.sharesRetainedBuffer(with: previousHeaders)
            ? newHeaders : filteredUngroupedHeaders + appended
        let extendedNavigation = navigationHeaders.sharesRetainedBuffer(with: filteredUngroupedHeaders)
            ? extendedFiltered : navigationHeaders + appended

        var extendedDateSections = dateSections
        var newlyVisibleSectionRows: [MessageHeader] = []
        if groupByDate {
            if !newVisibleParentRows.isEmpty {
                let tailSections = MessageListSectionVisibility.sections(
                    from: MessageListDateGrouping.sections(
                        for: newVisibleParentRows,
                        pinnedIDs: pinnedMessageIDs,
                        referenceDate: referenceDate,
                        calendar: calendar,
                        dateOverrides: [:]
                    ),
                    collapsedIDs: collapsedDateSectionIDs
                )
                for section in tailSections {
                    if let lastIdx = extendedDateSections.indices.last,
                       extendedDateSections[lastIdx].id == section.id {
                        var combined = extendedDateSections[lastIdx].headers
                        combined.append(contentsOf: section.headers)
                        let collapsed = extendedDateSections[lastIdx].isCollapsed
                        extendedDateSections[lastIdx] = MessageListVisibleDateSection(
                            title: section.title,
                            isCollapsed: collapsed,
                            headers: combined
                        )
                        if !collapsed {
                            newlyVisibleSectionRows.append(contentsOf: section.headers)
                        }
                    } else {
                        extendedDateSections.append(section)
                        if !section.isCollapsed {
                            newlyVisibleSectionRows.append(contentsOf: section.headers)
                        }
                    }
                }
            }
        } else {
            newlyVisibleSectionRows = newVisibleParentRows
        }

        var extendedSelection = selectionProjection
        extendedSelection.appendTail(
            sourceRows: appended,
            visibleRows: newlyVisibleSectionRows,
            id: { $0.id },
            threadKey: { groupByThread ? $0.threadID : nil }
        )

        return MessageListPresentationSnapshot(
            headers: extendedHeaders,
            filteredUngroupedHeaders: extendedFiltered,
            ungroupedDateOverrides: ungroupedDateOverrides,
            navigationHeaders: extendedNavigation,
            dateSections: extendedDateSections,
            unreadHeaderCount: unreadHeaderCount + addedUnreadCount,
            pinnedHeaderCount: pinnedHeaderCount,
            headersByThreadID: updatedThreads,
            visibleIndexesByHeaderID: extendedIndexes,
            selectionProjection: extendedSelection,
            sourceID: sourceID
        )
    }

    private init(
        headers: [MessageHeader],
        filteredUngroupedHeaders: [MessageHeader],
        ungroupedDateOverrides: [MessageHeader.ID: Date],
        navigationHeaders: [MessageHeader],
        dateSections: [MessageListVisibleDateSection],
        unreadHeaderCount: Int,
        pinnedHeaderCount: Int,
        headersByThreadID: MessageListThreadIndex,
        visibleIndexesByHeaderID: [MessageHeader.ID: Int],
        selectionProjection: MessageListSelectionProjection<MessageHeader.ID>,
        sourceID: MailSourceID?
    ) {
        self.headers = headers
        self.filteredUngroupedHeaders = filteredUngroupedHeaders
        self.ungroupedDateOverrides = ungroupedDateOverrides
        self.navigationHeaders = navigationHeaders
        self.dateSections = dateSections
        self.unreadHeaderCount = unreadHeaderCount
        self.pinnedHeaderCount = pinnedHeaderCount
        self.headersByThreadID = headersByThreadID
        self.visibleIndexesByHeaderID = visibleIndexesByHeaderID
        self.selectionProjection = selectionProjection
        self.sourceID = sourceID
    }
}

enum MessageListVisibleHeaders {
    static func sortedRows(
        from visibleHeaders: [MessageHeader],
        by order: MailboxSortOrder,
        groupByThread: Bool,
        pinnedIDs: Set<MessageHeader.ID>,
        effectiveDateOverrides: [MessageHeader.ID: Date]
    ) -> (headers: [MessageHeader], dateOverrides: [MessageHeader.ID: Date]) {
        let parents = headers(from: visibleHeaders, groupByThread: groupByThread, pinnedIDs: pinnedIDs)
        let rowDateOverrides = MessageListRowDatePolicy.overrides(
            for: parents,
            from: visibleHeaders,
            groupKey: { groupByThread ? $0.threadID : nil },
            itemID: \.id,
            date: \.date,
            effectiveDateOverrides: effectiveDateOverrides
        )
        return (
            MessageListSortPolicy.sorted(
                parents,
                by: order,
                pinnedIDs: pinnedIDs,
                dateOverrides: rowDateOverrides
            ),
            rowDateOverrides
        )
    }

    static func headers(
        from headers: [MessageHeader],
        groupByThread: Bool,
        pinnedIDs: Set<MessageHeader.ID> = []
    ) -> [MessageHeader] {
        guard groupByThread else {
            return promotedPinnedHeaders(headers, pinnedIDs: pinnedIDs)
        }
        // A mailbox of single-message threads needs no second header array.
        var seen = Set<String>()
        seen.reserveCapacity(headers.count)
        guard let duplicate = headers.firstIndex(where: { !seen.insert($0.threadID).inserted }) else {
            return promotedPinnedHeaders(headers, pinnedIDs: pinnedIDs)
        }
        var result: [MessageHeader] = []
        result.reserveCapacity(headers.count - 1)
        result.append(contentsOf: headers[..<duplicate])
        for header in headers[(duplicate + 1)...] where seen.insert(header.threadID).inserted {
            result.append(header)
        }
        return promotedPinnedHeaders(result, pinnedIDs: pinnedIDs)
    }

    private static func promotedPinnedHeaders(
        _ headers: [MessageHeader],
        pinnedIDs: Set<MessageHeader.ID>
    ) -> [MessageHeader] {
        guard !pinnedIDs.isEmpty else { return headers }
        let pinned = headers.filter { pinnedIDs.contains($0.id) }
        let unpinned = headers.filter { !pinnedIDs.contains($0.id) }
        return pinned + unpinned
    }
}

enum MessageListNavigationHeaders {
    static func headers(
        from headers: [MessageHeader],
        threadContext: [MessageHeader] = [],
        pinnedIDs: Set<MessageHeader.ID> = []
    ) -> [MessageHeader] {
        // A matching conversation exposes its replies inline, even when those
        // replies do not match the list filter. Keep the same context in the reader.
        if threadContext.isEmpty || headers.sharesRetainedBuffer(with: threadContext) {
            return MessageListVisibleHeaders.headers(from: headers, groupByThread: false, pinnedIDs: pinnedIDs)
        }
        let threadIDs = Set(headers.map(\.threadID))
        let matchedIDs = Set(headers.map(\.id))
        let replies = threadContext.filter {
            threadIDs.contains($0.threadID) && !matchedIDs.contains($0.id)
        }
        return MessageListVisibleHeaders.headers(
            from: headers + replies,
            groupByThread: false,
            pinnedIDs: pinnedIDs
        )
    }
}
