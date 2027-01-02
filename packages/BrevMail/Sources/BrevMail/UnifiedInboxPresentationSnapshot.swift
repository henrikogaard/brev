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

/// Reuses the unified presentation projection when navigation reconciliation
/// and SwiftUI body evaluation observe the same inputs in one update. The
/// item array is matched by buffer identity — comparing it element-by-element
/// cost O(n) on every body evaluation even when nothing changed.
final class UnifiedInboxPresentationSnapshotCache {
    struct Key: Equatable {
        let pinnedMessageIDsRaw: String
        let groupByDate: Bool
        let collapsedDateSectionIDs: Set<MessageListDateSection.ID>
        let groupByThread: Bool
        let activeInboxCategory: InboxCategory
        let inboxClassificationModeRaw: String
        var inboxCategoryOverrideRevision = 0
        let workflowVisibilityMode: LocalMessageWorkflowVisibilityMode
        let workflowState: LocalMessageWorkflowState
        let mailboxFilter: MailboxFilterQuery
        var savedSearchText = ""
        let savedSearchQuery: SmartMailbox.SavedQuery?
        let mailboxSortOrder: MailboxSortOrder
        var snoozeWakePromotionEligible = false
        let temporalInvalidationKey: MailboxListTemporalInvalidationKey
        let calendarDay: Date
        let calendarIdentifier: Calendar.Identifier
        let calendarTimeZoneIdentifier: String
        let localeIdentifier: String
    }

    private var key: Key?
    /// Retained so the buffer-identity check stays sound: a stored array's
    /// backing storage cannot be freed and reallocated while we hold it.
    private var items: [UnifiedInboxItem]?
    private var value: UnifiedInboxPresentationSnapshot?

    func snapshot(
        for key: Key,
        items: [UnifiedInboxItem],
        build: () -> UnifiedInboxPresentationSnapshot
    ) -> UnifiedInboxPresentationSnapshot {
        if self.key == key, let storedItems = self.items, let value {
            if items.sharesRetainedBuffer(with: storedItems) { return value }
            if let patched = Self.patched(value, key: key, from: storedItems, to: items) {
                self.items = items
                self.value = patched
                return patched
            }
        }
        let value = build()
        self.key = key
        self.items = items
        self.value = value
        return value
    }

    /// Opening a message marks it read. That changes one row, not which rows are listed or
    /// their order, so reuse the sort, conversations and sections. Returns nil when any other
    /// field changed or the current filter or sort depends on the edit.
    private static func patched(
        _ snapshot: UnifiedInboxPresentationSnapshot,
        key: Key,
        from old: [UnifiedInboxItem],
        to new: [UnifiedInboxItem]
    ) -> UnifiedInboxPresentationSnapshot? {
        guard old.count == new.count, key.savedSearchQuery == nil else { return nil }
        let readIsStructural = key.mailboxFilter.activeFilters.contains(.unread) || key.mailboxSortOrder == .unreadFirst
        let flagIsStructural = key.mailboxFilter.activeFilters.contains(.flagged) || key.mailboxSortOrder == .flaggedFirst
        var changes: [SourceMessageID: MessageHeader] = [:]
        var unreadDelta = 0
        for index in new.indices where old[index] != new[index] {
            var expected = old[index]
            let header = new[index].header
            if expected.header.isRead != header.isRead {
                guard !readIsStructural else { return nil }
                unreadDelta += header.isRead ? -1 : 1
                expected.header.isRead = header.isRead
            }
            if expected.header.isFlagged != header.isFlagged || expected.header.flagColor != header.flagColor {
                guard !flagIsStructural else { return nil }
                expected.header.isFlagged = header.isFlagged
                expected.header.flagColor = header.flagColor
            }
            if expected.header.snippet != header.snippet {
                // Preview text can decide the inbox category.
                guard key.activeInboxCategory == .all else { return nil }
                expected.header.snippet = header.snippet
            }
            guard expected == new[index] else { return nil }
            changes[SourceMessageID(sourceID: expected.sourceID, messageID: header.id)] = header
        }
        return changes.isEmpty ? snapshot : snapshot.updatingHeaders(changes, unreadDelta: unreadDelta)
    }
}

struct UnifiedInboxDateSection: Identifiable, Equatable {
    let title: String
    let totalCount: Int
    let isCollapsed: Bool
    let visibleItems: [UnifiedInboxItem]

    var id: String { title }
}

struct UnifiedInboxPresentationSnapshot {
    let visibleItems: [UnifiedInboxItem]
    let dateSections: [UnifiedInboxDateSection]
    let pinnedMessageIDs: Set<MessageHeader.ID>
    /// Messages per thread, keyed by `UnifiedInboxThreadGrouping.key(for:)`.
    /// Empty when thread grouping is off.
    let threadCounts: [String: Int]
    /// Unread/pinned tallies over the *source* item list, not the visible
    /// projection. The folder-stats footer reads them every body evaluation;
    /// deriving them here keeps that O(n) pass inside the cached build.
    let unreadItemCount: Int
    let pinnedItemCount: Int
    /// Eligible items grouped by `UnifiedInboxThreadGrouping.key(for:)`,
    /// each bucket sorted oldest → newest. An expanded row reads its children
    /// from the bucket in O(thread size) instead of filtering every item.
    let itemsByThreadKey: MailThreadIndex<UnifiedInboxItem>

    /// Reconciliation can be the first reader after a page arrives. Share
    /// its filter and sort with the next render and split by source only
    /// when a reader actually needs the ungrouped navigation order.
    private final class NavigationCache {
        var pending: [UnifiedInboxItem]?
        var headersBySource: [MailSourceID: [MessageHeader]] = [:]

        init(_ items: [UnifiedInboxItem]) {
            pending = items
        }

        /// The same order with edited headers, split again only where a mailbox changed.
        init(_ previous: NavigationCache, items: [UnifiedInboxItem], changes: [SourceMessageID: MessageHeader]) {
            guard previous.pending == nil else {
                pending = items
                return
            }
            headersBySource = previous.headersBySource
            for (sourceID, changed) in Dictionary(grouping: changes, by: \.key.sourceID) {
                let headers = Dictionary(uniqueKeysWithValues: changed.map { ($0.key.messageID, $0.value) })
                headersBySource[sourceID] = headersBySource[sourceID]?.map { headers[$0.id] ?? $0 }
            }
        }
    }

    private let navigation: NavigationCache
    private let visibleIndexesByItemID: [UnifiedInboxItem.ID: Int]
    private let selectionProjection: MessageListSelectionProjection<SourceMessageID>

    init(
        visibleItems: [UnifiedInboxItem],
        pinnedMessageIDsRaw: String,
        groupByDate: Bool,
        collapsedDateSectionIDs: Set<MessageListDateSection.ID>,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        threadCounts: [String: Int] = [:],
        sourceItems: [UnifiedInboxItem]? = nil,
        effectiveDateOverrides: [SourceMessageID: Date] = [:],
        displayDateOverrides: [SourceMessageID: Date]? = nil
    ) {
        self.init(
            visibleItems: visibleItems,
            pinnedMessageIDs: Self.pinnedMessageIDs(from: pinnedMessageIDsRaw),
            groupByDate: groupByDate,
            collapsedDateSectionIDs: collapsedDateSectionIDs,
            referenceDate: referenceDate,
            calendar: calendar,
            threadCounts: threadCounts,
            sourceItems: sourceItems,
            effectiveDateOverrides: effectiveDateOverrides,
            displayDateOverrides: displayDateOverrides
        )
    }

    init(
        visibleItems: [UnifiedInboxItem],
        pinnedMessageIDs: Set<MessageHeader.ID>,
        groupByDate: Bool,
        collapsedDateSectionIDs: Set<MessageListDateSection.ID>,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        threadCounts: [String: Int] = [:],
        sourceItems: [UnifiedInboxItem]? = nil,
        eligibleItems: [UnifiedInboxItem]? = nil,
        effectiveDateOverrides: [SourceMessageID: Date] = [:],
        displayDateOverrides: [SourceMessageID: Date]? = nil
    ) {
        self.visibleItems = visibleItems
        self.pinnedMessageIDs = pinnedMessageIDs
        self.threadCounts = threadCounts
        let sourceItems = sourceItems ?? visibleItems
        unreadItemCount = sourceItems.reduce(into: 0) { count, item in
            count += item.header.isRead ? 0 : 1
        }
        pinnedItemCount = pinnedMessageIDs.isEmpty ? 0 : sourceItems.reduce(into: 0) { count, item in
            count += pinnedMessageIDs.contains(item.pinID) ? 1 : 0
        }
        let eligibleItems = eligibleItems ?? sourceItems
        navigation = NavigationCache(eligibleItems)
        itemsByThreadKey = MailThreadIndex(
            eligibleItems, key: UnifiedInboxThreadGrouping.key(for:), date: \.header.date
        )
        visibleIndexesByItemID = Dictionary(
            uniqueKeysWithValues: visibleItems.enumerated().map { ($0.element.id, $0.offset) }
        )
        dateSections = groupByDate
            ? Self.makeDateSections(
                items: visibleItems,
                pinnedMessageIDs: pinnedMessageIDs,
                collapsedDateSectionIDs: collapsedDateSectionIDs,
                referenceDate: referenceDate,
                calendar: calendar,
                effectiveDateOverrides: displayDateOverrides ?? effectiveDateOverrides
            )
            : []
        selectionProjection = MessageListSelectionProjection(
            sourceRows: eligibleItems,
            visibleRows: groupByDate && (!pinnedMessageIDs.isEmpty || !collapsedDateSectionIDs.isEmpty)
                ? dateSections.flatMap(\.visibleItems) : visibleItems,
            id: { SourceMessageID(sourceID: $0.sourceID, messageID: $0.header.id) },
            threadKey: {
                let key = UnifiedInboxThreadGrouping.key(for: $0)
                return threadCounts[key] != nil ? key : nil
            },
            canExpand: { (threadCounts[$0] ?? 1) > 1 }
        )
    }

    /// A copy with edited headers and the same rows, order, conversations and sections.
    fileprivate func updatingHeaders(
        _ changes: [SourceMessageID: MessageHeader], unreadDelta: Int
    ) -> UnifiedInboxPresentationSnapshot {
        let messageIDs = Set(changes.keys.map(\.messageID))
        func patch(_ items: [UnifiedInboxItem]) -> [UnifiedInboxItem] {
            var copy = items
            for index in items.indices where messageIDs.contains(items[index].header.id) {
                let id = SourceMessageID(sourceID: items[index].sourceID, messageID: items[index].header.id)
                if let header = changes[id] { copy[index].header = header }
            }
            return copy
        }
        let eligible = patch(itemsByThreadKey.rows)
        let patched = UnifiedInboxPresentationSnapshot(
            visibleItems: patch(visibleItems),
            dateSections: dateSections.map { section in
                UnifiedInboxDateSection(
                    title: section.title, totalCount: section.totalCount,
                    isCollapsed: section.isCollapsed, visibleItems: patch(section.visibleItems)
                )
            },
            pinnedMessageIDs: pinnedMessageIDs,
            threadCounts: threadCounts,
            unreadItemCount: max(0, unreadItemCount + unreadDelta),
            pinnedItemCount: pinnedItemCount,
            itemsByThreadKey: itemsByThreadKey.replacingSource(eligible),
            navigation: NavigationCache(navigation, items: eligible, changes: changes),
            visibleIndexesByItemID: visibleIndexesByItemID,
            selectionProjection: selectionProjection
        )
        #if os(macOS)
        // Arrow keys and automatic read marks alternate, so keep the row order between them.
        patched.keyboard.keys = keyboard.keys
        patched.keyboard.order = keyboard.order?.updatingHeaders(changes)
        #endif
        return patched
    }

    private init(
        visibleItems: [UnifiedInboxItem],
        dateSections: [UnifiedInboxDateSection],
        pinnedMessageIDs: Set<MessageHeader.ID>,
        threadCounts: [String: Int],
        unreadItemCount: Int,
        pinnedItemCount: Int,
        itemsByThreadKey: MailThreadIndex<UnifiedInboxItem>,
        navigation: NavigationCache,
        visibleIndexesByItemID: [UnifiedInboxItem.ID: Int],
        selectionProjection: MessageListSelectionProjection<SourceMessageID>
    ) {
        self.visibleItems = visibleItems
        self.dateSections = dateSections
        self.pinnedMessageIDs = pinnedMessageIDs
        self.threadCounts = threadCounts
        self.unreadItemCount = unreadItemCount
        self.pinnedItemCount = pinnedItemCount
        self.itemsByThreadKey = itemsByThreadKey
        self.navigation = navigation
        self.visibleIndexesByItemID = visibleIndexesByItemID
        self.selectionProjection = selectionProjection
    }

    @MainActor
    func navigationHeaders(for sourceID: MailSourceID) -> [MessageHeader] {
        if let items = navigation.pending {
            for item in items {
                navigation.headersBySource[item.sourceID, default: []].append(item.header)
            }
            navigation.pending = nil
        }
        return navigation.headersBySource[sourceID] ?? []
    }

    func visibleBulkRowIDs(expandedThreadKeys: Set<String>) -> Set<UnifiedInboxItem.ID> {
        Set(displayedRows(parents: displayedParents, expandedThreadKeys: expandedThreadKeys).lazy.map(\.id))
    }

    /// The messages a bulk action works on: the checked ones, with the older messages of each
    /// closed conversation in the same account and folder.
    func bulkTargetIDs(
        for selection: Set<UnifiedInboxItem.ID>, expandedThreadKeys: Set<String>
    ) -> Set<UnifiedInboxItem.ID> {
        var ids = selection
        for row in visibleItems where selection.contains(row.id) {
            let key = UnifiedInboxThreadGrouping.key(for: row)
            guard (threadCounts[key] ?? 1) > 1, !expandedThreadKeys.contains(key) else { continue }
            for member in itemsByThreadKey[key] ?? []
                where member.sourceID == row.sourceID && member.header.folderID == row.header.folderID {
                ids.insert(member.id)
            }
        }
        return ids
    }

    private var displayedParents: [UnifiedInboxItem] {
        guard !dateSections.isEmpty, !pinnedMessageIDs.isEmpty || dateSections.contains(where: \.isCollapsed) else {
            return visibleItems
        }
        return dateSections.flatMap(\.visibleItems)
    }

    private func displayedRows(parents: [UnifiedInboxItem], expandedThreadKeys: Set<String>) -> [UnifiedInboxItem] {
        let expanded = expandedThreadKeys.filter { (threadCounts[$0] ?? 1) > 1 }
        return UnifiedInboxListView.keyboardNavigableSequence(
            parents: parents, members: { itemsByThreadKey[$0] ?? [] }, expandedThreadKeys: expanded
        )
    }

    #if os(macOS)
    // One cache belongs to one immutable presentation. Any new filter,
    // grouping, sort or item buffer creates a new presentation automatically.
    private final class KeyboardCache {
        var keys = Set<String>()
        var order: UnifiedInboxKeyboardOrder?
    }

    private let keyboard = KeyboardCache()

    @MainActor
    func keyboardOrder(expandedThreadKeys: Set<String>) -> UnifiedInboxKeyboardOrder {
        if let order = keyboard.order, keyboard.keys == expandedThreadKeys { return order }
        let parents = displayedParents
        let model = MessageListThreadKeyboardModel<UnifiedInboxItem.ID>.flattened(
            parents: parents,
            expandedThreadKeys: expandedThreadKeys,
            id: \.id,
            threadKey: { item in
                let key = UnifiedInboxThreadGrouping.key(for: item)
                return (threadCounts[key] ?? 1) > 1 ? key : nil
            },
            members: { itemsByThreadKey[$0] ?? [] }
        )
        let items = displayedRows(parents: parents, expandedThreadKeys: expandedThreadKeys)
        let order = UnifiedInboxKeyboardOrder(model: model, items: items)
        keyboard.keys = expandedThreadKeys
        keyboard.order = order
        return order
    }
    #endif

    func selectedRowID(
        selectedMessageID: MessageHeader.ID?, selectedSourceID: MailSourceID?,
        expandedThreadIDs: Set<String>
    ) -> UnifiedInboxItem.ID? {
        guard let selectedMessageID, let selectedSourceID,
              let row = selectionProjection.visibleID(
                  for: SourceMessageID(sourceID: selectedSourceID, messageID: selectedMessageID),
                  expandedThreadIDs: expandedThreadIDs
              ) else { return nil }
        return "\(row.sourceID.accountID):\(row.sourceID.mailboxID):\(row.messageID)"
    }

    static func pinnedMessageIDs(from rawValue: String) -> Set<MessageHeader.ID> {
        Set(rawValue.split(separator: "\n").map(String.init))
    }

    func visibleIndex(for itemID: UnifiedInboxItem.ID) -> Int? {
        visibleIndexesByItemID[itemID]
    }

    /// Resolve a represented selection without substituting its parent or a colliding provider ID.
    func shortcutTarget(messageID: MessageHeader.ID?, source: MailSourceID?) -> UnifiedInboxItem? {
        guard let messageID, let source, let rowID = selectedRowID(selectedMessageID: messageID, selectedSourceID: source,
                                                                   expandedThreadIDs: []),
            let index = visibleIndex(for: rowID) else { return nil }
        let row = visibleItems[index]
        if row.sourceID == source, row.header.id == messageID { return row }
        return itemsByThreadKey[UnifiedInboxThreadGrouping.key(for: row)]?.first {
            $0.sourceID == source && $0.header.id == messageID
        }
    }

    private static func makeDateSections(
        items: [UnifiedInboxItem],
        pinnedMessageIDs: Set<MessageHeader.ID>,
        collapsedDateSectionIDs: Set<MessageListDateSection.ID>,
        referenceDate: Date,
        calendar: Calendar,
        effectiveDateOverrides: [SourceMessageID: Date]
    ) -> [UnifiedInboxDateSection] {
        var groupedItems: [(title: String, items: [UnifiedInboxItem])] = []
        var pinnedItems: [UnifiedInboxItem] = []

        let grouping = MessageListDateGrouping.ReferenceContext(referenceDate: referenceDate, calendar: calendar)
        var currentTitle: String?
        var currentItems: [UnifiedInboxItem] = []
        for item in items {
            if !pinnedMessageIDs.isEmpty, pinnedMessageIDs.contains(item.pinID) {
                pinnedItems.append(item)
                continue
            }
            let title = grouping.sectionTitle(
                for: effectiveDateOverrides[
                    SourceMessageID(sourceID: item.sourceID, messageID: item.header.id)
                ] ?? item.header.date
            )
            if currentTitle == title {
                currentItems.append(item)
            } else {
                appendGroup(title: currentTitle, items: currentItems, to: &groupedItems)
                currentTitle = title
                currentItems = [item]
            }
        }
        appendGroup(title: currentTitle, items: currentItems, to: &groupedItems)
        if !pinnedItems.isEmpty {
            groupedItems.insert((title: "Pinned", items: pinnedItems), at: 0)
        }

        return groupedItems.map { group in
            let isCollapsed = collapsedDateSectionIDs.contains(group.title)
            return UnifiedInboxDateSection(
                title: group.title,
                totalCount: group.items.count,
                isCollapsed: isCollapsed,
                visibleItems: isCollapsed ? [] : group.items
            )
        }
    }

    private static func appendGroup(
        title: String?,
        items: [UnifiedInboxItem],
        to groups: inout [(title: String, items: [UnifiedInboxItem])]
    ) {
        guard let title, !items.isEmpty else { return }
        groups.append((title: title, items: items))
    }
}

#if os(macOS)
/// Row IDs include the account and mailbox, just like ScrollViewReader.
final class UnifiedInboxKeyboardOrder {
    /// Stepping and ←/→ disclosure over the displayed rows.
    let model: MessageListThreadKeyboardModel<UnifiedInboxItem.ID>
    private let itemsByID: [UnifiedInboxItem.ID: UnifiedInboxItem]

    init(model: MessageListThreadKeyboardModel<UnifiedInboxItem.ID>, items: [UnifiedInboxItem]) {
        self.model = model
        itemsByID = Dictionary(items.map { ($0.id, $0) }) { first, _ in first }
    }

    private init(_ previous: UnifiedInboxKeyboardOrder, changes: [SourceMessageID: MessageHeader]) {
        model = previous.model
        var items = previous.itemsByID
        for (id, header) in changes {
            let key = "\(id.sourceID.accountID):\(id.sourceID.mailboxID):\(id.messageID)"
            items[key]?.header = header
        }
        itemsByID = items
    }

    /// The same row order with edited headers.
    func updatingHeaders(_ changes: [SourceMessageID: MessageHeader]) -> UnifiedInboxKeyboardOrder {
        UnifiedInboxKeyboardOrder(self, changes: changes)
    }

    func item(for id: UnifiedInboxItem.ID?) -> UnifiedInboxItem? {
        id.flatMap { itemsByID[$0] }
    }

    func adjacent(to id: UnifiedInboxItem.ID?, forward: Bool) -> UnifiedInboxItem? {
        item(for: model.adjacent(to: id, forward: forward))
    }
}
#endif
