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
import BrevDesign
import Foundation

/// Browsing model behind the Contacts surface (ADR-0072).
///
/// Reads the synced cache only — `load()` never issues provider
/// requests, so an offline launch renders the last complete snapshot.
/// Provider traffic happens solely inside `syncNow`, which the user
/// triggers explicitly. One unreadable source cache never blanks the
/// others; the failure surfaces inline while healthy sources keep
/// rendering.
@Observable
@MainActor
public final class ContactsBrowsingModel {
    /// One alphabetical bucket in the contacts list.
    public struct LetterSection: Identifiable, Hashable, Sendable {
        public let id: String
        /// The section letter, or "#" for non-letter names.
        public let letter: String
        public var contacts: [PIMContact]

        public init(id: String, letter: String, contacts: [PIMContact]) {
            self.id = id
            self.letter = letter
            self.contacts = contacts
        }
    }

    // MARK: - State

    /// Contacts sources known to the coordinator, in coordinator order.
    public private(set) var sources: [PIMSource] = []
    /// Disconnected source IDs whose retained cache may be browsed read-only.
    public private(set) var retainedSourceIDs: [PIMSource.ID] = []
    /// Discovered collections (address books / contact groups) per
    /// source; empty when discovery never ran.
    public private(set) var collectionsBySource:
        [PIMSource.ID: [PIMCollection]] = [:] {
        didSet { invalidateFilterMemo() }
    }

    /// All cached contacts across contacts sources, name-sorted.
    public private(set) var contacts: [PIMContact] = [] {
        didSet { invalidateContactsMemo() }
    }

    public private(set) var isLoading = false
    /// Inline error text for the last failed load or sync pass.
    public private(set) var lastError: String?
    /// Sources currently running a Sync Now pass.
    public private(set) var syncingSourceIDs: Set<PIMSource.ID> = []

    /// Local-only query over the cached contact fields.
    public var searchText = "" {
        didSet { invalidateFilterMemo() }
    }

    /// Group/address-book filter — nil shows every visible collection.
    public var selectedCollectionID: PIMCollection.ID? {
        didSet { invalidateFilterMemo() }
    }

    /// Selection shared between the list and the detail pane.
    public var selectedContactID: PIMContact.ID?
    /// One-line notice when a brev://contact deep link names a record
    /// that is no longer in the cache (#10).
    public private(set) var deepLinkNotice: String?

    private let coordinator: PIMSourceCoordinator?
    private let collectionService: PIMCollectionService?
    let contactSyncService: PIMContactSyncService?
    private let now: () -> Date
    /// Whether load() finished at least once — deep links ensure the
    /// cache is loaded before they reveal so a cold window cannot
    /// report a miss on data it never read.
    private var didLoad = false
    /// Counts the reads of the cache. One that began earlier can finish later, and must not
    /// put back older items.
    private var startedReads = 0
    private var shownRead = 0

    /// What the search reads, in the order of `contacts`.
    @ObservationIgnored private var searchTexts: [ContactSearchText] = []
    @ObservationIgnored private var memoizedVisibleContacts: [PIMContact]?
    @ObservationIgnored private var memoizedSections: [LetterSection]?
    @ObservationIgnored private var memoizedContactsByID: [PIMContact.ID: PIMContact]?
    @ObservationIgnored private var memoizedLastSyncAt: Date??

    private func invalidateFilterMemo() {
        memoizedVisibleContacts = nil
        memoizedSections = nil
    }

    private func invalidateContactsMemo() {
        invalidateFilterMemo()
        memoizedContactsByID = nil
        memoizedLastSyncAt = nil
    }

    /// - Parameters:
    ///   - coordinator: Source registry; nil in sessions without PIM.
    ///   - collectionService: Collection cache for visibility + groups.
    ///   - contactSyncService: Contact cache and Sync Now owner.
    ///   - now: Clock, injected for tests.
    public init(
        coordinator: PIMSourceCoordinator? = nil,
        collectionService: PIMCollectionService? = nil,
        contactSyncService: PIMContactSyncService? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.coordinator = coordinator
        self.collectionService = collectionService
        self.contactSyncService = contactSyncService
        self.now = now
    }

    // MARK: - Derived state

    /// Contacts the list shows: hidden collections excluded, the group
    /// filter and search applied, name-sorted. A contact whose
    /// collection has no discovery record still shows — it was synced
    /// while visible. Google contacts are account-wide; their
    /// membership is carried by `groupKeys`.
    public var visibleContacts: [PIMContact] {
        _ = contacts
        _ = collectionsBySource
        _ = selectedCollectionID
        _ = searchText
        if let cached = memoizedVisibleContacts {
            return cached
        }
        let collections = collectionsBySource.values.joined()
        let selected = selectedCollectionID.flatMap { id in collections.first { $0.id == id } }
        let isShown = shownFilter
        let query = ContactSearchQuery(searchText)
        let computed = zip(contacts, searchTexts).filter { contact, text in
            if let isShown, !isShown(contact) { return false }
            // CardDAV records bind to one collection; Google records
            // carry group memberships.
            if let collectionID = contact.collectionID {
                if let selectedCollectionID, collectionID != selectedCollectionID { return false }
            } else {
                if selectedCollectionID != nil {
                    guard let selected, selected.sourceID == contact.sourceID,
                          contact.groupKeys.contains(selected.providerKey) else { return false }
                }
            }
            return query.map(text.matches) ?? true
        }.map(\.0)
        memoizedVisibleContacts = computed
        return computed
    }

    /// Every contact outside hidden groups and address books, before the
    /// filter and the search. A record is hidden only when every group or
    /// collection it belongs to is hidden.
    var shownContacts: [PIMContact] {
        guard let shownFilter else { return contacts }
        return contacts.filter(shownFilter)
    }

    /// Nil when no group or address book is hidden.
    private var shownFilter: ((PIMContact) -> Bool)? {
        let hidden = collectionsBySource.values.joined().filter { !$0.isVisible }
        guard !hidden.isEmpty else { return nil }
        let hiddenIDs = Set(hidden.map(\.id))
        let hiddenKeys = Dictionary(grouping: hidden, by: \.sourceID).mapValues { Set($0.map(\.providerKey)) }
        return { contact in
            if let collectionID = contact.collectionID { return !hiddenIDs.contains(collectionID) }
            guard let keys = hiddenKeys[contact.sourceID], !contact.groupKeys.isEmpty else { return true }
            return !contact.groupKeys.allSatisfy(keys.contains)
        }
    }

    /// Alphabetical sections for the list, "#" last.
    public var sections: [LetterSection] {
        let visible = visibleContacts
        if let cached = memoizedSections {
            return cached
        }
        var byLetter: [String: [PIMContact]] = [:]
        for contact in visible {
            byLetter[
                ContactPresentation.sectionKey(for: contact),
                default: []
            ].append(contact)
        }
        let computed = byLetter.keys.sorted { lhs, rhs in
            if lhs == "#" { return false }
            if rhs == "#" { return true }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }.map { letter in
            LetterSection(
                id: letter,
                letter: letter,
                contacts: byLetter[letter] ?? []
            )
        }
        memoizedSections = computed
        return computed
    }

    /// The most recent cache write across loaded contacts — the
    /// "Updated" label's timestamp. Nil when the cache is empty.
    public var lastSyncAt: Date? {
        _ = contacts
        if let cached = memoizedLastSyncAt {
            return cached
        }
        let computed = contacts.map(\.syncedAt).max()
        memoizedLastSyncAt = .some(computed)
        return computed
    }

    /// Sources whose cached data may be stale — failed, needs
    /// reauthentication, or disconnected while the cache stays readable
    /// (ADR-0072 kept-cache contract).
    public var staleSources: [PIMSource] {
        sources.filter {
            switch $0.status {
            case .failed, .authenticationRequired, .disconnected:
                true
            case .connecting, .ready, .syncing, .permissionLimited:
                false
            }
        }
    }

    /// Whether any contacts source exists — drives the empty state that
    /// points at Settings rather than a bare "no contacts".
    public var hasSources: Bool {
        !sources.isEmpty || hasRetainedCache
    }

    /// Whether at least one disconnected cache is available for browsing.
    public var hasRetainedCache: Bool {
        !retainedSourceIDs.isEmpty
    }

    /// Whether Sync Now can run for a source in this session — the
    /// service exists and the source sits in a syncable status.
    public func canSyncNow(_ source: PIMSource) -> Bool {
        contactSyncService != nil
            && [
                PIMSourceStatus.ready, .syncing, .permissionLimited, .failed
            ].contains(source.status)
    }

    /// The cached record behind a selection, if it still exists.
    public func contact(id: PIMContact.ID?) -> PIMContact? {
        guard let id else { return nil }
        _ = contacts
        if let map = memoizedContactsByID {
            return map[id]
        }
        let built = Dictionary(contacts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        memoizedContactsByID = built
        return built[id]
    }

    /// The collection a contact belongs to, for provenance on detail.
    /// Google contacts may carry several group keys; the first known
    /// collection wins.
    public func collection(for contact: PIMContact) -> PIMCollection? {
        let collections = collectionsBySource[contact.sourceID] ?? []
        if let collectionID = contact.collectionID {
            return collections.first { $0.id == collectionID }
        }
        return contact.groupKeys
            .compactMap { key in collections.first { $0.providerKey == key } }
            .first
    }

    /// The source a contact belongs to, for provenance on detail.
    public func source(for contact: PIMContact) -> PIMSource? {
        sources.first { $0.id == contact.sourceID }
    }

    /// Every discovered collection across contacts sources — the group
    /// filter's options.
    public var allCollections: [PIMCollection] {
        collectionsBySource.values.flatMap { $0 }
            .sorted {
                $0.displayName.localizedCaseInsensitiveCompare(
                    $1.displayName
                ) == .orderedAscending
            }
    }

    // MARK: - Change observation

    /// Re-runs `load()` on every coordinator source mutation, so a
    /// source connected (or removed) while this surface is open appears
    /// without reopening the window. Runs until the consuming task is
    /// cancelled; call from `.task`.
    public func observeSourceChanges() async {
        guard let coordinator else { return }
        for await _ in coordinator.changes() {
            await load()
        }
    }

    // MARK: - Loading

    /// Loads sources, collections, and the cached contacts. Cache-only —
    /// never contacts a provider.
    public func load() async {
        isLoading = true
        defer {
            isLoading = false
            didLoad = true
        }
        do {
            sources = try await coordinator?.allSources()
                .filter { $0.kind == .contacts } ?? []
        } catch {
            lastError = String(localized: "Couldn't load your contacts.", bundle: .module).explained(by: error)
            return
        }
        if let coordinator {
            await retainedSourceIDs =
                (try? coordinator.retainedSourceIDs(for: .contacts)) ?? []
        } else {
            retainedSourceIDs = []
        }
        await loadCollections()
        await loadContacts()
        reconcileSelection()
    }

    // MARK: - Deep links

    /// Hides the notice about a link that could not be opened. Following
    /// another link also clears it.
    public func dismissDeepLinkNotice() {
        deepLinkNotice = nil
    }

    /// Reveals the contact a brev://contact link names (#10).
    ///
    /// Ensures the cache has loaded at least once, then clears the
    /// search/group filters so the record is visible and selects it.
    /// A record that left the cache — the source was disconnected with
    /// its cache cleared, or the link is stale — fails safe: the
    /// selection clears and an inline notice explains the miss instead
    /// of silently landing on an unrelated contact.
    public func revealContact(id: PIMContact.ID) async {
        if !didLoad { await load() }
        guard let contact = contacts.first(where: { $0.id == id }) else {
            selectedContactID = nil
            deepLinkNotice = String(
                localized:
                "This contact is no longer in Brev. It may have been deleted, or its account removed.",
                bundle: .module
            )
            return
        }
        deepLinkNotice = nil
        searchText = ""
        selectedCollectionID = nil
        selectedContactID = contact.id
    }

    private func loadCollections() async {
        guard let collectionService else {
            collectionsBySource = [:]
            return
        }
        var map: [PIMSource.ID: [PIMCollection]] = [:]
        for sourceID in cacheSourceIDs {
            // A store read failure must not blank the source — its rows
            // render without group metadata instead.
            await map[sourceID] =
                (try? collectionService.collections(for: sourceID))
                    ?? []
        }
        collectionsBySource = map
        // A group or list that was hidden or removed can't stay chosen.
        if let selectedCollectionID,
           !map.values.joined().contains(where: { $0.id == selectedCollectionID && $0.isVisible }) {
            self.selectedCollectionID = nil
        }
    }

    private func loadContacts() async {
        guard let contactSyncService else {
            searchTexts = []
            contacts = []
            return
        }
        startedReads += 1
        let read = startedReads
        var all: [PIMContact] = []
        var failedSources: [String] = []
        for sourceID in cacheSourceIDs {
            do {
                try await all.append(
                    contentsOf: contactSyncService.contacts(
                        for: sourceID
                    )
                )
            } catch {
                // One unreadable cache must not blank the others.
                failedSources.append(sourceName(for: sourceID))
            }
        }
        let prepared = await Self.prepared(all)
        guard read > shownRead else { return }
        shownRead = read
        searchTexts = prepared.searchTexts
        contacts = prepared.contacts
        if failedSources.isEmpty {
            lastError = nil
        } else {
            lastError = String(
                localized:
                "Couldn't read what is saved for \(failedSources.formatted(.list(type: .and))).",
                bundle: .module
            )
        }
    }

    /// Runs off the main actor, since an address book can hold thousands of contacts.
    private nonisolated static func prepared(
        _ contacts: [PIMContact]
    ) async -> (contacts: [PIMContact], searchTexts: [ContactSearchText]) {
        let sorted = contacts.sorted {
            $0.displayName.localizedStandardCompare($1.displayName)
                == .orderedAscending
        }
        return (sorted, sorted.map(ContactSearchText.init))
    }

    // MARK: - Sync

    /// User-initiated sync for one contacts source; reloads the cache
    /// afterward so the list reflects the fresh snapshot.
    public func syncNow(sourceID: PIMSource.ID) async {
        await sync([sourceID])
    }

    private func sync(_ requestedIDs: [PIMSource.ID]) async {
        guard let contactSyncService else { return }
        let sourceIDs = requestedIDs.filter { id in
            sources.contains { $0.id == id } && !syncingSourceIDs.contains(id)
        }
        guard !sourceIDs.isEmpty else { return }
        syncingSourceIDs.formUnion(sourceIDs)
        var unfinished = Set(sourceIDs)
        defer { syncingSourceIDs.subtract(unfinished) }
        let reasons = await PIMSyncPass.run(sourceIDs) { [collectionService] sourceID in
            try await collectionService?.retryMissingDiscovery(for: sourceID)
            return try await contactSyncService.syncNow(sourceID: sourceID).failures.first?.message
        } finished: { sourceID in
            // The last one stays marked until its items are shown.
            guard unfinished.count > 1 else { return }
            unfinished.remove(sourceID)
            syncingSourceIDs.remove(sourceID)
        }
        // Reloading clears `lastError`, so the reasons come after it.
        await load()
        let failures = sourceIDs.compactMap { id -> String? in
            guard let reason = reasons[id], let source = sources.first(where: { $0.id == id }) else { return nil }
            return PIMProblem.unsavedSyncFailure(of: source, reason: reason)
        }
        if !failures.isEmpty { lastError = failures.joined(separator: "\n") }
    }

    /// Whether any source can run a Sync Now pass right now.
    public var canSyncAny: Bool {
        sources.contains { canSyncNow($0) }
    }

    /// Syncs every syncable source — the toolbar's single Sync action.
    /// The cache is reloaded once, after the last source.
    public func syncAll() async {
        await sync(sources.filter(canSyncNow).map(\.id))
    }

    var cacheSourceIDs: [PIMSource.ID] {
        var ids = sources.map(\.id)
        for id in retainedSourceIDs where !ids.contains(id) {
            ids.append(id)
        }
        return ids
    }

    func sourceName(for sourceID: PIMSource.ID) -> String {
        sources.first { $0.id == sourceID }?.displayName
            ?? String(localized: "Not connected", bundle: .module)
    }

    // MARK: - Selection

    /// Drops a stale selection after reloads; never auto-selects — the
    /// detail pane shows a placeholder until the user picks a contact.
    private func reconcileSelection() {
        guard let selectedContactID else { return }
        if !contacts.contains(where: { $0.id == selectedContactID }) {
            self.selectedContactID = nil
        }
    }
}
