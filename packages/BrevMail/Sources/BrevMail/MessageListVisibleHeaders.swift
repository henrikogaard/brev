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
        return snapshot.updatingMetadataInPlace(updatedByID: changes, unreadDelta: 0)
    }

    /// Patches read/flag metadata in place without re-sorting, re-grouping
    /// threads, or recomputing date sections when active filters and sort
    /// order do not depend on read or flag state.
    func patchMetadataInPlace(
        ids: Set<MessageHeader.ID>,
        newHeaders: [MessageHeader],
        mutate: (inout MessageHeader) -> Void
    ) {
        guard !ids.isEmpty,
              let key,
              let currentHeaders = headers,
              let currentValue = value,
              currentHeaders.count == newHeaders.count,
              !key.mailboxFilter.activeFilters.contains(.unread),
              !key.mailboxFilter.activeFilters.contains(.flagged),
              key.mailboxSortOrder != .unreadFirst,
              key.mailboxSortOrder != .flaggedFirst
        else { return }

        var unreadDelta = 0
        var updatedByID: [MessageHeader.ID: MessageHeader] = [:]
        updatedByID.reserveCapacity(ids.count)
        for header in currentHeaders where ids.contains(header.id) {
            var copy = header
            mutate(&copy)
            // Only patch in place when structural grouping/sorting keys are unchanged.
            guard copy.date == header.date,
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
            unreadDelta: unreadDelta
        )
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
    let headersByThreadID: [String: [MessageHeader]]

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
        pinnedHeaderCount = sourceHeaders.reduce(into: 0) { count, header in
            count += pinnedMessageIDs.contains(header.id) ? 1 : 0
        }
        headersByThreadID = Dictionary(grouping: sourceHeaders, by: \.threadID)
            .mapValues { $0.sorted { $0.date < $1.date } }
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
            visibleRows: groupByDate ? dateSections.flatMap(\.visibleHeaders) : headers,
            id: { $0.id }, threadKey: { groupsThreads ? $0.threadID : nil }
        )
    }

    fileprivate mutating func applyDisclosure(_ collapsed: Set<String>, source: [MessageHeader], threaded: Bool) {
        guard !dateSections.isEmpty else { return }
        for index in dateSections.indices {
            dateSections[index].isCollapsed = collapsed.contains(dateSections[index].id)
        }
        selectionProjection = MessageListSelectionProjection(
            sourceRows: source, visibleRows: dateSections.flatMap(\.visibleHeaders),
            id: { $0.id }, threadKey: { threaded ? $0.threadID : nil }
        )
    }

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
        unreadDelta: Int
    ) -> MessageListPresentationSnapshot {
        func patch(_ array: [MessageHeader]) -> [MessageHeader] {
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
        var touchedThreads = Set<String>()
        for header in updatedByID.values where touchedThreads.insert(header.threadID).inserted {
            if let bucket = patchedThreads[header.threadID] {
                patchedThreads[header.threadID] = patch(bucket)
            }
        }
        return MessageListPresentationSnapshot(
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
    }

    private init(
        headers: [MessageHeader],
        filteredUngroupedHeaders: [MessageHeader],
        ungroupedDateOverrides: [MessageHeader.ID: Date],
        navigationHeaders: [MessageHeader],
        dateSections: [MessageListVisibleDateSection],
        unreadHeaderCount: Int,
        pinnedHeaderCount: Int,
        headersByThreadID: [String: [MessageHeader]],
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
        var seen = Set<String>()
        var result: [MessageHeader] = []
        result.reserveCapacity(headers.count)
        for header in headers where seen.insert(header.threadID).inserted {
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
