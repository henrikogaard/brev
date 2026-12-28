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

import Foundation

/// What one collection sync produced (ADR-0072 sync rule 1).
///
/// Two shapes share the type:
/// - Incremental: `events` upserts into the cached set,
///   `removedItemKeys` deletes from it, and `isFullSnapshot` is false.
/// - Full snapshot: `events` plus the cached records whose item keys
///   appear in `keptItemKeys` become the complete new set. Providers
///   that return every item (Google full sync, initial sync-collection)
///   leave `keptItemKeys` empty; the DAV ETag-diff fallback lists the
///   unchanged hrefs it confirmed instead of refetching them.
public struct PIMEventSyncResult: Sendable, Hashable {
    /// Records to insert or replace, keyed by provider item key.
    public var events: [PIMEvent]
    /// Provider item keys removed on the provider side (tombstones).
    public var removedItemKeys: [String]
    /// Provider item keys confirmed unchanged by a full listing; their
    /// cached records carry into the new snapshot.
    public var keptItemKeys: [String]
    /// Opaque next-generation cursor token, when the provider gave one.
    public var nextCursorToken: String?
    /// True when the result describes the collection's complete state.
    public var isFullSnapshot: Bool

    public init(
        events: [PIMEvent] = [],
        removedItemKeys: [String] = [],
        keptItemKeys: [String] = [],
        nextCursorToken: String? = nil,
        isFullSnapshot: Bool = false
    ) {
        self.events = events
        self.removedItemKeys = removedItemKeys
        self.keptItemKeys = keptItemKeys
        self.nextCursorToken = nextCursorToken
        self.isFullSnapshot = isFullSnapshot
    }
}

/// Identity of a synced item for stale-href superseding.
///
/// A DAV server may move an item to a new resource name without
/// reporting the old path as removed. The dead-href copy would
/// otherwise stay cached beside the live record and keep rendering —
/// and every write to it would 412 against a path that no longer
/// exists. Sync merges drop a cached record when an incoming item
/// shares this identity but carries a different provider item key.
struct PIMSyncItemIdentity: Hashable, Sendable {
    /// The item's UID (VEVENT/VTODO/VCARD UID property).
    var uid: String
    /// Recurrence id for event exceptions sharing a UID; nil for
    /// master records and for contact/task items.
    var recurrenceID: Date?

    init(uid: String, recurrenceID: Date? = nil) {
        self.uid = uid
        self.recurrenceID = recurrenceID
    }
}

/// Sync failures that are not source-setup errors (ADR-0072).
public enum PIMEventSyncError: Error, Sendable, Hashable, LocalizedError {
    /// The stored cursor was rejected (Google 410, DAV invalid
    /// sync-token). The service retries once as a full sync.
    case cursorExpired
    /// The credential was rejected or lacks the feature's scope.
    case authenticationRequired
    /// Connectivity or an unspecified transport failure.
    case transportFailed
    /// The provider answered with a status or body Brev cannot use.
    case invalidResponse
    /// The server does not implement the advertised sync mechanism;
    /// the caller may retry through a fallback path.
    case unsupportedServer
    /// The source kind is not served by this sync engine.
    case unsupportedKind

    public var errorDescription: String? {
        switch self {
        case .cursorExpired:
            return String(
                localized: "Brev has to download everything again. Sync once more.",
                bundle: .module
            )
        case .authenticationRequired:
            return String(
                localized: "The server didn't accept the saved sign-in. Connect the account again in Settings → Accounts.",
                bundle: .module
            )
        case .transportFailed:
            return String(
                localized: "Brev couldn't reach the server. Check the connection and try again.",
                bundle: .module
            )
        case .invalidResponse:
            return String(
                localized: "The server sent an answer Brev didn't expect. Sync again.",
                bundle: .module
            )
        case .unsupportedServer:
            return String(
                localized: "The server does not support calendar sync.",
                bundle: .module
            )
        case .unsupportedKind:
            return String(
                localized: "This account doesn't offer calendars.",
                bundle: .module
            )
        }
    }
}

/// Aggregate outcome of a source sync pass (ADR-0072 failure isolation).
public struct PIMEventSyncSummary: Sendable, Hashable {
    /// One collection that failed without disturbing the others.
    public struct CollectionFailure: Sendable, Hashable {
        public let collectionID: PIMCollection.ID
        /// Short diagnostic; not localized.
        public let message: String

        public init(collectionID: PIMCollection.ID, message: String) {
            self.collectionID = collectionID
            self.message = message
        }
    }

    /// Collections whose new generation committed.
    public var syncedCollections = 0
    /// Records inserted or replaced across all collections.
    public var upsertedEvents = 0
    /// Cached records removed by provider tombstones.
    public var removedEvents = 0
    /// Per-collection failures. A failure never blanks that collection's
    /// prior snapshot.
    public var failures: [CollectionFailure] = []

    public init() {}
}
