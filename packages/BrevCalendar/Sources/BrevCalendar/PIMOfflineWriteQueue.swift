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

// MARK: - Error classification

/// Classifies PIM write errors into offline-queueable transport failures vs.
/// immediate non-retryable failures (auth, 400 validation, 412 conflict, read-only).
public enum PIMOfflineWriteErrorClassifier {
    /// Returns `true` only when `error` represents an offline or unreachable
    /// transport failure, or a server that is busy or failing for now, so the
    /// write should be queued for replay.
    ///
    /// This includes a lost answer and a 5xx: edits and deletes carry a precondition, so a repeat is safe.
    /// A create must also check `mayHaveBeenSaved(_:)`.
    ///
    /// Authentication (401/403), validation/bad-request (400 / invalidResponse),
    /// conflict (409/412), missing-credential, unsupported-provider, and read-only
    /// errors always return `false` so they surface immediately and are never queued.
    public static func shouldQueueOffline(_ error: any Error) -> Bool {
        if let interruption = error as? PIMWriteInterruption {
            switch interruption {
            case .outcomeUnknown, .serverError, .rateLimited: return true
            case .notAllowed, .rejected: return false
            }
        }
        if let eventError = error as? PIMEventWriteService.WriteError {
            return eventError == .transportFailed
        }
        if let contactError = error as? PIMContactWriteService.WriteError {
            return contactError == .transportFailed
        }
        if let taskError = error as? PIMTaskWriteService.WriteError {
            return taskError == .transportFailed
        }
        if let davEvent = error as? PIMDAVEventWriter.WriteError {
            return davEvent == .transportFailed
        }
        if let googleEvent = error as? GoogleCalendarEventWriter.WriteError {
            return googleEvent == .transportFailed
        }
        if let davContact = error as? PIMDAVContactWriter.WriteError {
            return davContact == .transportFailed
        }
        if let googleContact = error as? GooglePeopleContactWriter.WriteError {
            return googleContact == .transportFailed
        }
        if let davTask = error as? PIMDAVTaskWriter.WriteError {
            return davTask == .transportFailed
        }
        if let googleTask = error as? GoogleTaskWriter.WriteError {
            return googleTask == .transportFailed
        }
        if let urlError = error as? URLError {
            return Self.offlineURLErrorCodes.contains(urlError.code)
        }
        return false
    }

    /// Whether the server may have carried out the request that failed with `error`.
    static func mayHaveBeenSaved(_ error: any Error) -> Bool {
        switch error as? PIMWriteInterruption {
        case .outcomeUnknown, .serverError: true
        case .rateLimited, .notAllowed, .rejected, nil: false
        }
    }

    /// The outcome of a replay that failed with `error` for now, or `nil` when the error needs the user.
    static func deferral(for error: any Error, of operation: PIMOfflineWriteOperation) -> PIMOfflineWriteReplayOutcome? {
        guard shouldQueueOffline(error) else { return nil }
        let interruption = error as? PIMWriteInterruption
        // Some servers answer 500 to one object they cannot handle. It must not block the rest for good.
        if case .serverError = interruption, operation.attemptCount >= 10 { return nil }
        return .deferred(errorMessage: error.localizedDescription, retryAfter: interruption?.retryAfter)
    }

    private static let offlineURLErrorCodes = PIMWriteInterruption.neverSent.union([.networkConnectionLost, .timedOut])
}

// MARK: - Queued operation & conflict models

/// What an edit does to the photo of a Google contact, which goes to Google in a request of its own.
/// `replacing` is the address of the photo on the server that it replaces or removes: the one the user
/// saw, or one that Brev has sent since.
enum PIMContactPhotoChange: Codable, Sendable, Equatable {
    case keep
    case set(replacing: String?)
    case remove(replacing: String?)

    var replacedPhotoURL: String? {
        switch self {
        case .keep: nil
        case .set(let url), .remove(let url): url
        }
    }

    func replacing(_ url: String?) -> PIMContactPhotoChange {
        switch self {
        case .keep: .keep
        case .set: .set(replacing: url)
        case .remove: .remove(replacing: url)
        }
    }
}

/// One pending Calendar, Contacts, or Tasks write captured while offline.
///
/// Strictly scoped to a single `sourceID` so replay and source removal stay
/// isolated per PIM source.
public struct PIMOfflineWriteOperation: Codable, Sendable, Identifiable, Equatable {
    /// Provider-neutral mutation payload for Calendar, Contacts, and Tasks.
    public enum Payload: Codable, Sendable, Equatable {
        // Calendar events
        case createEvent(event: PIMEvent, collection: PIMCollection)
        case updateEvent(event: PIMEvent, collection: PIMCollection)
        case deleteEvent(event: PIMEvent, collection: PIMCollection)
        case updateEventOccurrence(
            exception: PIMEvent,
            originalStart: Date,
            master: PIMEvent,
            collection: PIMCollection
        )
        case deleteEventOccurrence(
            originalStart: Date,
            master: PIMEvent,
            collection: PIMCollection
        )

        // Contacts
        case createContact(contact: PIMContact, collection: PIMCollection?)
        case updateContact(contact: PIMContact)
        case deleteContact(contact: PIMContact)

        // Tasks
        case createTask(task: PIMTask, collection: PIMCollection)
        case updateTask(task: PIMTask, collection: PIMCollection)
        case deleteTask(task: PIMTask, collection: PIMCollection)
        case moveTask(
            task: PIMTask,
            parent: String?,
            previous: String?,
            collection: PIMCollection
        )
        case moveTaskCollection(
            task: PIMTask,
            to: PIMCollection,
            from: PIMCollection
        )

        /// The PIM domain this operation targets.
        public var kind: PIMSourceKind {
            switch self {
            case .createEvent, .updateEvent, .deleteEvent,
                 .updateEventOccurrence, .deleteEventOccurrence:
                .calendar
            case .createContact, .updateContact, .deleteContact:
                .contacts
            case .createTask, .updateTask, .deleteTask,
                 .moveTask, .moveTaskCollection:
                .tasks
            }
        }

        // Provider IDs can recur in different calendars, books, and task lists.
        var targetCollectionID: PIMCollection.ID? {
            switch self {
            case .createEvent(_, let collection), .updateEvent(_, let collection), .deleteEvent(_, let collection),
                 .updateEventOccurrence(_, _, _, let collection), .deleteEventOccurrence(_, _, let collection),
                 .createTask(_, let collection), .updateTask(_, let collection), .deleteTask(_, let collection),
                 .moveTask(_, _, _, let collection), .moveTaskCollection(_, _, let collection):
                collection.id
            case .createContact(let contact, let collection):
                collection?.id ?? contact.collectionID
            case .updateContact(let contact), .deleteContact(let contact):
                contact.collectionID
            }
        }

        /// The provider item key targeted at enqueue time, when the operation
        /// mutates an existing record.
        public var targetProviderItemKey: String? {
            switch self {
            case .createEvent, .createContact, .createTask:
                nil
            case .updateEvent(let event, _), .deleteEvent(let event, _):
                event.providerItemKey
            case .updateEventOccurrence(_, _, let master, _),
                 .deleteEventOccurrence(_, let master, _):
                master.providerItemKey
            case .updateContact(let contact), .deleteContact(let contact):
                contact.providerItemKey
            case .updateTask(let task, _),
                 .deleteTask(let task, _),
                 .moveTask(let task, _, _, _),
                 .moveTaskCollection(let task, _, _):
                task.providerItemKey
            }
        }

        /// True when sending the operation twice could leave two items on the server.
        var createsItem: Bool {
            switch self {
            case .createEvent, .createContact, .createTask, .moveTaskCollection: true
            default: false
            }
        }

        /// True when the operation creates a brand-new item identity in another
        /// collection rather than mutating the origin item in place.
        var isCrossItemMove: Bool {
            if case .moveTaskCollection = self {
                return true
            }
            return false
        }

        /// Returns a copy of this payload with a chained server-assigned item
        /// key, ETag, and canonical task state applied to its target record so
        /// queued dependent operations stay valid across interrupted replay
        /// passes, cache evictions, and restarts.
        func applying(
            itemKey: String?,
            version: String?,
            canonicalTaskState: PIMOfflineChainedTaskState? = nil,
            preservedTaskFields: Set<PIMOfflinePreservedTaskField> = []
        ) -> Payload {
            func apply(
                toKey key: inout String,
                version currentVersion: inout String?
            ) {
                // An event that was saved without an answer about its version has a new one that nobody knows.
                if kind == .calendar, itemKey != nil { currentVersion = nil }
                if let itemKey {
                    if key != itemKey {
                        key = itemKey
                        currentVersion = version
                    } else if let version {
                        currentVersion = version
                    }
                } else if let version {
                    currentVersion = version
                }
            }

            func applyTaskCanonical(
                to task: inout PIMTask,
                preservedFields: Set<PIMOfflinePreservedTaskField>
            ) {
                apply(toKey: &task.providerItemKey, version: &task.providerVersion)
                canonicalTaskState?.applying(to: &task, preservedFields: preservedFields)
            }

            switch self {
            case .createEvent, .createContact, .createTask:
                return self
            case .updateEvent(var event, let collection):
                apply(toKey: &event.providerItemKey, version: &event.providerVersion)
                return .updateEvent(event: event, collection: collection)
            case .deleteEvent(var event, let collection):
                apply(toKey: &event.providerItemKey, version: &event.providerVersion)
                return .deleteEvent(event: event, collection: collection)
            case .updateEventOccurrence(let exception, let originalStart, var master, let collection):
                apply(toKey: &master.providerItemKey, version: &master.providerVersion)
                return .updateEventOccurrence(
                    exception: exception,
                    originalStart: originalStart,
                    master: master,
                    collection: collection
                )
            case .deleteEventOccurrence(let originalStart, var master, let collection):
                apply(toKey: &master.providerItemKey, version: &master.providerVersion)
                return .deleteEventOccurrence(
                    originalStart: originalStart,
                    master: master,
                    collection: collection
                )
            case .updateContact(var contact):
                apply(toKey: &contact.providerItemKey, version: &contact.providerVersion)
                return .updateContact(contact: contact)
            case .deleteContact(var contact):
                apply(toKey: &contact.providerItemKey, version: &contact.providerVersion)
                return .deleteContact(contact: contact)
            case .updateTask(var task, let collection):
                applyTaskCanonical(to: &task, preservedFields: preservedTaskFields)
                return .updateTask(task: task, collection: collection)
            case .deleteTask(var task, let collection):
                apply(toKey: &task.providerItemKey, version: &task.providerVersion)
                if let canonicalUID = canonicalTaskState?.uid {
                    task.uid = canonicalUID
                }
                return .deleteTask(task: task, collection: collection)
            case .moveTask(var task, let parent, let previous, let collection):
                applyTaskCanonical(
                    to: &task,
                    preservedFields: Set(PIMOfflinePreservedTaskField.allCases)
                )
                return .moveTask(
                    task: task,
                    parent: parent,
                    previous: previous,
                    collection: collection
                )
            case .moveTaskCollection(var task, let to, let from):
                applyTaskCanonical(to: &task, preservedFields: preservedTaskFields)
                return .moveTaskCollection(task: task, to: to, from: from)
            }
        }
    }

    public let id: UUID
    public let sourceID: PIMSource.ID
    public let kind: PIMSourceKind
    public let payload: Payload
    /// Stable local cache record ID affected by this operation so views can
    /// render a pending-sync badge and chained offline operations stay linked.
    public let localItemID: String
    /// Optional upstream local item ID when this operation depends on a
    /// different optimistic record than `localItemID` (for example, a
    /// cross-list task move whose destination placeholder has a new
    /// `localItemID` while its origin delete depends on the earlier create).
    public let originLocalItemID: String?
    /// Human-readable label for the edited event, contact, or task.
    public let itemTitle: String
    public let createdAt: Date
    public var attemptCount: Int
    public var lastError: String?
    /// Set to `true` when the user explicitly retries a 412 conflict so replay
    /// re-resolves the freshest cached ETag precondition before sending.
    public var resolveLatestPrecondition: Bool
    // After a cross-list copy only the original version may be deleted, even on explicit Retry.
    var isMoveCleanup = false
    /// Set on disk before a create is sent and cleared by its answer. After a crash it tells that
    /// the server may already have the item.
    var isSending = false
    /// An `.updateContact` that changes only the photo. Its other fields can be older than later edits.
    var isPhotoOnly = false
    /// What an `.updateContact` does to the photo. The payload cannot tell, because a contact without a
    /// photo may never have had one. `nil` in queue files from before Brev recorded it.
    var photoChange: PIMContactPhotoChange?
    /// Whether an earlier attempt may have put a photo on the server that Brev never heard about. Set on
    /// disk before a waiting photo is sent, because Brev can quit before the answer.
    var mayHaveSentPhoto = false
    /// Writable task content fields that this offline operation left unchanged
    /// relative to the cached record at enqueue time, so replay preserves any
    /// canonical updates produced by earlier queued operations on those fields.
    public var preservedUnchangedTaskFields: Set<PIMOfflinePreservedTaskField>

    /// Convenience view indicating whether `.due` is preserved across replay.
    public var preservesUnchangedDueOnReplay: Bool {
        preservedUnchangedTaskFields.contains(.due)
    }

    public init(
        id: UUID = UUID(),
        sourceID: PIMSource.ID,
        payload: Payload,
        localItemID: String,
        originLocalItemID: String? = nil,
        itemTitle: String,
        createdAt: Date = Date(),
        attemptCount: Int = 0,
        lastError: String? = nil,
        resolveLatestPrecondition: Bool = false,
        preservedUnchangedTaskFields: Set<PIMOfflinePreservedTaskField> = [],
        preservesUnchangedDueOnReplay: Bool = false
    ) {
        self.id = id
        self.sourceID = sourceID
        kind = payload.kind
        self.payload = payload
        self.localItemID = localItemID
        self.originLocalItemID = originLocalItemID
        self.itemTitle = itemTitle
        self.createdAt = createdAt
        self.attemptCount = attemptCount
        self.lastError = lastError
        self.resolveLatestPrecondition = resolveLatestPrecondition
        var fields = preservedUnchangedTaskFields
        if preservesUnchangedDueOnReplay {
            fields.insert(.due)
        }
        self.preservedUnchangedTaskFields = fields
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case sourceID
        case kind
        case payload
        case localItemID
        case originLocalItemID
        case itemTitle
        case createdAt
        case attemptCount
        case lastError
        case resolveLatestPrecondition
        case isMoveCleanup
        case isSending
        case isPhotoOnly
        case photoChange
        case mayHaveSentPhoto
        case preservedUnchangedTaskFields
        case preservesUnchangedDueOnReplay
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        sourceID = try container.decode(PIMSource.ID.self, forKey: .sourceID)
        kind = try container.decode(PIMSourceKind.self, forKey: .kind)
        payload = try container.decode(Payload.self, forKey: .payload)
        localItemID = try container.decode(String.self, forKey: .localItemID)
        originLocalItemID = try container.decodeIfPresent(String.self, forKey: .originLocalItemID)
        itemTitle = try container.decode(String.self, forKey: .itemTitle)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        attemptCount = try container.decode(Int.self, forKey: .attemptCount)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        isMoveCleanup = try container.decodeIfPresent(Bool.self, forKey: .isMoveCleanup) ?? false
        isSending = try container.decodeIfPresent(Bool.self, forKey: .isSending) ?? false
        isPhotoOnly = try container.decodeIfPresent(Bool.self, forKey: .isPhotoOnly) ?? false
        photoChange = try container.decodeIfPresent(PIMContactPhotoChange.self, forKey: .photoChange)
        mayHaveSentPhoto = try container.decodeIfPresent(Bool.self, forKey: .mayHaveSentPhoto) ?? false
        resolveLatestPrecondition = try container.decodeIfPresent(Bool.self, forKey: .resolveLatestPrecondition) ?? false
        var fields = try container.decodeIfPresent(
            Set<PIMOfflinePreservedTaskField>.self,
            forKey: .preservedUnchangedTaskFields
        ) ?? []
        if try container.decodeIfPresent(Bool.self, forKey: .preservesUnchangedDueOnReplay) == true {
            fields.insert(.due)
        }
        preservedUnchangedTaskFields = fields
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sourceID, forKey: .sourceID)
        try container.encode(kind, forKey: .kind)
        try container.encode(payload, forKey: .payload)
        try container.encode(localItemID, forKey: .localItemID)
        try container.encodeIfPresent(originLocalItemID, forKey: .originLocalItemID)
        try container.encode(itemTitle, forKey: .itemTitle)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(attemptCount, forKey: .attemptCount)
        try container.encodeIfPresent(lastError, forKey: .lastError)
        if isMoveCleanup { try container.encode(true, forKey: .isMoveCleanup) }
        if isSending { try container.encode(true, forKey: .isSending) }
        if isPhotoOnly { try container.encode(true, forKey: .isPhotoOnly) }
        try container.encodeIfPresent(photoChange, forKey: .photoChange)
        if mayHaveSentPhoto { try container.encode(true, forKey: .mayHaveSentPhoto) }
        try container.encode(resolveLatestPrecondition, forKey: .resolveLatestPrecondition)
        try container.encode(preservedUnchangedTaskFields, forKey: .preservedUnchangedTaskFields)
        try container.encode(preservesUnchangedDueOnReplay, forKey: .preservesUnchangedDueOnReplay)
    }

    func applyingChainedIdentity(
        itemKey: String?,
        version: String?,
        canonicalTaskState: PIMOfflineChainedTaskState? = nil
    ) -> PIMOfflineWriteOperation {
        guard !isMoveCleanup else { return self }
        let updatedTitle: String = if preservedUnchangedTaskFields.contains(.title),
                                      let canonicalTitle = canonicalTaskState?.title {
            canonicalTitle
        } else {
            itemTitle
        }
        var updated = PIMOfflineWriteOperation(
            id: id,
            sourceID: sourceID,
            payload: payload.applying(
                itemKey: itemKey,
                version: version,
                canonicalTaskState: canonicalTaskState,
                preservedTaskFields: preservedUnchangedTaskFields
            ),
            localItemID: localItemID,
            originLocalItemID: originLocalItemID,
            itemTitle: updatedTitle,
            createdAt: createdAt,
            attemptCount: attemptCount,
            lastError: lastError,
            resolveLatestPrecondition: resolveLatestPrecondition,
            preservedUnchangedTaskFields: preservedUnchangedTaskFields
        )
        updated.isPhotoOnly = isPhotoOnly
        updated.photoChange = photoChange
        updated.mayHaveSentPhoto = mayHaveSentPhoto
        return updated
    }

    /// Whether the operation changes one of these local items, or moves it on.
    func depends(on localItemIDs: Set<String>) -> Bool {
        localItemIDs.contains(localItemID) || originLocalItemID.map(localItemIDs.contains) == true
    }

    /// Prefix used for temporary local provider keys assigned to offline creates
    /// before replay receives a server-assigned ID/href.
    public static let offlinePendingKeyPrefix = "offline-pending-"

    /// Deterministic temporary provider item key for an offline create.
    public static func makeOfflinePendingKey(operationID: UUID) -> String {
        offlinePendingKeyPrefix + operationID.uuidString.lowercased()
    }

    /// True when `providerItemKey` belongs to an offline-created record that
    /// has not yet received a server-assigned ID or href.
    public static func isOfflinePendingKey(_ providerItemKey: String) -> Bool {
        providerItemKey.hasPrefix(offlinePendingKeyPrefix)
    }
}

/// An unrecoverable replay failure (such as HTTP 412 precondition failure)
/// preserved alongside the user's queued write so edits are never silently lost.
public struct PIMOfflineWriteConflict: Codable, Sendable, Identifiable, Equatable {
    /// Classification of why replay could not commit automatically.
    public enum Reason: String, Codable, Sendable {
        /// HTTP 412 / 409: remote changed since the local edit was queued.
        case preconditionFailed
        /// Server rejected the change (e.g. bad request, read-only, missing target).
        case rejectedByServer
        /// Source credentials or scopes were rejected during replay.
        case authenticationRequired
        /// The answer to a create was lost and the provider offers no way to look the item up.
        /// It may already be saved, so only the user can decide to send it again. Also a photo that waits
        /// for a contact whose photo on the server may come from an earlier attempt, and an event change that
        /// met a server problem (5xx) on the last of many tries.
        case outcomeUnknown
    }

    public let id: UUID
    public let operation: PIMOfflineWriteOperation
    public let reason: Reason
    /// Human-readable localized detail safe for UI display.
    public let message: String
    public let detectedAt: Date

    public init(
        id: UUID = UUID(),
        operation: PIMOfflineWriteOperation,
        reason: Reason,
        message: String,
        detectedAt: Date = Date()
    ) {
        self.id = id
        self.operation = operation
        self.reason = reason
        self.message = message
        self.detectedAt = detectedAt
    }

    /// Whether later changes to the same event wait until the user decides about this one.
    ///
    /// They go without it when the server has refused a Retry too, for another reason than a newer version. A
    /// sync does not help then. A server problem is no refusal, so they still wait after one. The delete that ends a
    /// move only applies to the version that was moved, so Retry never makes it overwrite anything.
    var holdsLaterChanges: Bool {
        // Without its create, the event has no address on the server.
        if operation.payload.createsItem { return true }
        return !operation.isMoveCleanup && !(operation.resolveLatestPrecondition && reason == .rejectedByServer)
    }
}

/// Writable task content fields that can be preserved from earlier queued
/// operations during FIFO offline replay when a later operation left them unchanged.
public enum PIMOfflinePreservedTaskField: String, Codable, Sendable, Hashable, CaseIterable {
    case title
    case notes
    case due
    case status
    case completedAt
    case links
}

/// Canonical server-returned task state propagated to dependent queued
/// operations for any fields those later operations left unchanged.
public struct PIMOfflineChainedTaskState: Sendable, Equatable {
    /// Server-assigned canonical UID.
    public let uid: String?
    /// Canonical task title.
    public let title: String?
    /// Canonical task notes.
    public let notes: String?
    /// Canonical server deadline, or `nil` when omitted or cleared.
    public let due: Date?
    /// Whether `due` represents a floating calendar date rather than a timed instant.
    public let isDueDateOnly: Bool
    /// Canonical completion/workflow status.
    public let status: PIMTaskStatus
    /// Canonical completion timestamp.
    public let completedAt: Date?
    /// Canonical attached links.
    public let links: [String]

    /// Creates a chained task-state snapshot from a canonical server-stored task.
    public init(task: PIMTask) {
        uid = task.uid
        title = task.title
        notes = task.notes
        due = task.due
        isDueDateOnly = task.isDueDateOnly
        status = task.status
        completedAt = task.completedAt
        links = task.links
    }

    /// Applies canonical UID and every field in `preservedFields` onto `task`.
    public func applying(
        to task: inout PIMTask,
        preservedFields: Set<PIMOfflinePreservedTaskField>
    ) {
        if let uid {
            task.uid = uid
        }
        if preservedFields.contains(.title) {
            task.title = title
        }
        if preservedFields.contains(.notes) {
            task.notes = notes
        }
        if preservedFields.contains(.due) {
            task.due = due
            task.dueIsDateOnly = isDueDateOnly
        }
        if preservedFields.contains(.status), preservedFields.contains(.completedAt) {
            task.status = status
            task.completedAt = completedAt
        }
        if preservedFields.contains(.links) {
            task.links = links
        }
    }
}

/// Context passed into an operation replay executor carrying re-resolved server
/// identities, ETags, and canonical task state produced by earlier FIFO operations
/// in the same pass.
public struct PIMOfflineWriteReplayContext: Sendable, Equatable {
    /// Server-assigned `providerItemKey` produced when an earlier queued create
    /// for the same `localItemID` succeeded during this replay pass.
    public let rekeyedItemKey: String?
    /// Latest server-returned `providerVersion` (ETag) produced by an earlier
    /// queued write on the same item during this replay pass.
    public let updatedVersion: String?
    /// Latest canonical server task state produced by an earlier queued task write
    /// on the same item during this replay pass.
    public let canonicalTaskState: PIMOfflineChainedTaskState?
    /// Whether the user explicitly retried a conflict and asked to re-resolve
    /// the latest synced ETag from the local cache.
    public let resolveLatestPrecondition: Bool

    public init(
        rekeyedItemKey: String? = nil,
        updatedVersion: String? = nil,
        canonicalTaskState: PIMOfflineChainedTaskState? = nil,
        resolveLatestPrecondition: Bool = false
    ) {
        self.rekeyedItemKey = rekeyedItemKey
        self.updatedVersion = updatedVersion
        self.canonicalTaskState = canonicalTaskState
        self.resolveLatestPrecondition = resolveLatestPrecondition
    }
}

/// Result of attempting to replay a single queued operation.
public enum PIMOfflineWriteReplayOutcome: Sendable, Equatable {
    /// Committed remotely; removes the op from the queue and propagates any
    /// new provider key, ETag, and canonical task state to dependent FIFO operations.
    case succeeded(
        rekeyedItemKey: String? = nil,
        updatedVersion: String? = nil,
        canonicalTaskState: PIMOfflineChainedTaskState? = nil
    )
    /// The destination committed a task copy. Persist its identity and the remaining conditional delete together.
    case taskCopied(original: PIMTask, created: PIMTask)
    /// Still offline, transient transport error or busy server; keeps the op
    /// queued and stops FIFO replay for this source until the next reconnect or
    /// sync, and for at least `retryAfter` seconds.
    case deferred(errorMessage: String, retryAfter: TimeInterval? = nil)
    /// Not sent, because another request about the same item is still on its way. Keeps the op queued
    /// and goes on with the next one.
    case waiting
    /// Auth/credential failure; keeps the op queued and stops replay for this
    /// source until re-authenticated.
    case pausedForAuthentication(errorMessage: String)
    /// Unrecoverable HTTP 412 conflict or server rejection; moves the op into
    /// `conflicts` without discarding user data.
    case conflicted(reason: PIMOfflineWriteConflict.Reason, message: String)
}

/// Aggregate result of a replay pass.
public struct PIMOfflineWriteReplaySummary: Sendable, Equatable {
    public var succeededCount: Int
    public var deferredCount: Int
    public var conflictCount: Int

    public init(
        succeededCount: Int = 0,
        deferredCount: Int = 0,
        conflictCount: Int = 0
    ) {
        self.succeededCount = succeededCount
        self.deferredCount = deferredCount
        self.conflictCount = conflictCount
    }

    public mutating func merge(_ other: PIMOfflineWriteReplaySummary) {
        succeededCount += other.succeededCount
        deferredCount += other.deferredCount
        conflictCount += other.conflictCount
    }
}

// MARK: - Queue actor

/// Thread-safe, per-source persistent offline write queue for Calendar,
/// Contacts, and Tasks (docs/design/calendar-contacts-tasks.md).
///
/// Persists pending operations and unresolved conflicts under each source's
/// `write-queue/` directory using iOS `completeFileProtectionUntilFirstUserAuthentication`
/// (matching `BrevStoreProtection`), or runs fully in memory for unit tests.
public actor PIMOfflineWriteQueue {
    /// Backing storage strategy.
    private enum Storage {
        case inMemory
        case fileBacked(rootURL: URL)
    }

    private let storage: Storage
    private let now: @Sendable () -> Date
    /// Runs before a queue file changes on disk. Tests throw here to act as a full disk.
    private let willChangeFile: @Sendable (URL) throws -> Void
    private let changeBroadcaster = PIMOfflineQueueChangeBroadcaster()

    private var pendingBySource: [PIMSource.ID: [PIMOfflineWriteOperation]] = [:]
    private var conflictsBySource: [PIMSource.ID: [PIMOfflineWriteConflict]] = [:]
    private var loadedSources: Set<PIMSource.ID> = []
    /// Sources whose pending list in memory is newer than `pending.json`.
    private var unsavedPendingSources: Set<PIMSource.ID> = []
    /// When each source may be contacted again after its server asked Brev to wait.
    private var retryDates: [PIMSource.ID: Date] = [:]
    private var replayingSourceIDs: Set<PIMSource.ID> = []

    /// File-backed queue sharing the per-source directory layout owned by
    /// `FilePIMSourceLocalDataStore`.
    public init(
        localDataStore: FilePIMSourceLocalDataStore,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        // Derive the root directory containing `<sourceID>/write-queue/`.
        let sentinelRoot = localDataStore
            .directory(for: "__root__")
            .deletingLastPathComponent()
        storage = .fileBacked(rootURL: sentinelRoot)
        self.now = now
        willChangeFile = { _ in }
    }

    /// File-backed queue anchored at a custom root directory (ideal for
    /// temp-directory persistence tests).
    public init(
        rootURL: URL,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(storage: .fileBacked(rootURL: rootURL), now: now)
    }

    init(rootURL: URL, willChangeFile: @escaping @Sendable (URL) throws -> Void) {
        self.init(storage: .fileBacked(rootURL: rootURL), now: { Date() }, willChangeFile: willChangeFile)
    }

    private init(
        storage: Storage,
        now: @escaping @Sendable () -> Date,
        willChangeFile: @escaping @Sendable (URL) throws -> Void = { _ in }
    ) {
        self.storage = storage
        self.now = now
        self.willChangeFile = willChangeFile
    }

    /// Ephemeral in-memory queue for fast unit tests.
    public static func inMemory(
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> PIMOfflineWriteQueue {
        PIMOfflineWriteQueue(storage: .inMemory, now: now)
    }

    // MARK: - Observation

    /// Emits whenever queued operations or conflicts change so editing models
    /// can refresh badges and conflict banners live.
    public nonisolated func changes() -> AsyncStream<Void> {
        changeBroadcaster.stream()
    }

    // MARK: - Queue operations

    /// Appends a pending write to the end of `operation.sourceID`'s FIFO queue, or in front of a
    /// photo that waits for the same contact.
    public func enqueue(_ operation: PIMOfflineWriteOperation) async throws {
        var list = try loadPending(for: operation.sourceID)
        list.insert(operation, at: Self.photoPosition(for: operation, in: list) ?? list.endIndex)
        try savePending(list, for: operation.sourceID)
        changeBroadcaster.emit()
    }

    /// Where a photo waits for the contact that `operation` changes. A photo is sent without an ETag
    /// and gets a new one, which an edit from before it does not know. The edit would be refused.
    private static func photoPosition(
        for operation: PIMOfflineWriteOperation,
        in list: [PIMOfflineWriteOperation]
    ) -> Int? {
        guard !operation.isPhotoOnly, let key = operation.payload.targetProviderItemKey else { return nil }
        return list.firstIndex { $0.isPhotoOnly && $0.payload.targetProviderItemKey == key }
    }

    /// Whether `operation` holds a photo choice for the contact. `localItemID` finds the changes to a
    /// contact that was created just now, which still have its temporary key.
    private static func changesPhoto(
        _ operation: PIMOfflineWriteOperation,
        of contact: PIMContact,
        localItemID: String? = nil
    ) -> Bool {
        guard case .updateContact(let target) = operation.payload, operation.photoChange != .keep else { return false }
        return target.providerItemKey == contact.providerItemKey || operation.localItemID == localItemID
    }

    /// The photo choices that wait, oldest first. A contact that waits to be created can hold the first one.
    private func photoChanges(of contact: PIMContact, localItemID: String? = nil) -> [PIMOfflineWriteOperation] {
        let waiting = (try? loadPending(for: contact.sourceID)) ?? []
        let refused = (try? loadConflicts(for: contact.sourceID)) ?? []
        return (refused.map(\.operation) + waiting)
            .filter { operation in
                if case .createContact(let created, _) = operation.payload {
                    return created.providerItemKey == contact.providerItemKey
                }
                return Self.changesPhoto(operation, of: contact, localItemID: localItemID)
            }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// The photo that the user chose last, when that was after `date` and it still waits. `nil` in `photo`
    /// is a removal. `replacedURL` is the address of the photo that the user saw then.
    func newestPhotoChoice(
        for contact: PIMContact,
        localItemID: String? = nil,
        after date: Date
    ) -> (photo: Data?, replacedURL: String?)? {
        guard let newest = photoChanges(of: contact, localItemID: localItemID).last, newest.createdAt > date,
              let change = newest.photoChange, case .updateContact(let choice) = newest.payload
        else { return nil }
        return (choice.photoData, change.replacedPhotoURL)
    }

    /// The time to record for a photo the user chooses now. It is later than that of every other choice
    /// that waits, also when the clock was set back. The files hold whole seconds.
    func photoChoiceDate(for contact: PIMContact, now: Date) -> Date {
        max(now, photoChanges(of: contact).last?.createdAt.addingTimeInterval(1) ?? now)
    }

    /// `operation` with what the older changes to the contact know about the photo on the server. The
    /// cache has no address for it while another photo waits.
    func withKnownServerPhoto(
        _ operation: PIMOfflineWriteOperation,
        of contact: PIMContact
    ) -> PIMOfflineWriteOperation {
        guard let change = operation.photoChange, change != .keep else { return operation }
        let older = photoChanges(of: contact).filter { $0.createdAt <= operation.createdAt }
        var updated = operation
        let address = change.replacedPhotoURL ?? older.compactMap { $0.photoChange?.replacedPhotoURL }.last
        updated.photoChange = change.replacing(address)
        updated.mayHaveSentPhoto = operation.mayHaveSentPhoto || older.contains(where: \.mayHaveSentPhoto)
        return updated
    }

    /// Settles the other photo choices for a contact when the one the user made at `date` has reached
    /// the server or waits as `waitingID`. Older ones are not sent any more, only the other fields of
    /// their changes. Newer ones stay and replace the photo that is on the server now. The one that
    /// waits is dropped if a newer one took its place while it was on its way.
    func settlePhotoChoices(
        of contact: PIMContact,
        localItemID: String? = nil,
        madeAt date: Date,
        waitingID: UUID? = nil
    ) {
        let choices = photoChanges(of: contact, localItemID: localItemID)
        let mayHaveSentOlder = choices.contains { $0.id == waitingID && $0.mayHaveSentPhoto }
        let isReplaced = choices.contains { $0.isPhotoOnly && $0.createdAt > date }
        func settled(_ operation: PIMOfflineWriteOperation) -> PIMOfflineWriteOperation? {
            guard Self.changesPhoto(operation, of: contact, localItemID: localItemID) else { return operation }
            if operation.id == waitingID { return isReplaced ? nil : operation }
            var updated = operation
            if operation.createdAt < date {
                if operation.isPhotoOnly { return nil }
                updated.photoChange = .keep
                updated.mayHaveSentPhoto = false
            } else if waitingID == nil, operation.createdAt > date {
                updated.photoChange = operation.photoChange?.replacing(contact.photoURL)
                // Without an address in the answer, the next sync shows a photo that Brev has sent.
                updated.mayHaveSentPhoto = contact.photoURL == nil && contact.photoData != nil
            } else if mayHaveSentOlder, operation.createdAt > date {
                updated.mayHaveSentPhoto = true
            }
            return updated
        }
        guard let pending = try? loadPending(for: contact.sourceID),
              let conflicts = try? loadConflicts(for: contact.sourceID)
        else { return }
        let newPending = pending.compactMap(settled)
        let newConflicts = conflicts.compactMap { conflict in
            settled(conflict.operation).map {
                PIMOfflineWriteConflict(
                    id: conflict.id, operation: $0, reason: conflict.reason, message: conflict.message,
                    detectedAt: conflict.detectedAt
                )
            }
        }
        guard newPending != pending || newConflicts != conflicts else { return }
        keepPending(newPending, for: contact.sourceID)
        try? saveConflicts(newConflicts, for: contact.sourceID)
        changeBroadcaster.emit()
    }

    /// Records whether a photo that is about to be sent, or has just failed, may be on the server.
    func setMayHaveSentPhoto(_ value: Bool, for operation: PIMOfflineWriteOperation) {
        guard var list = try? loadPending(for: operation.sourceID),
              let index = list.firstIndex(where: { $0.id == operation.id }), list[index].mayHaveSentPhoto != value
        else { return }
        list[index].mayHaveSentPhoto = value
        keepPending(list, for: operation.sourceID)
    }

    /// The changes to an event, or to any occurrence of it, that the server does not have. Both lists are in the
    /// order the user made the changes, and the refused ones are older than those that wait.
    func unsentChanges(
        to event: PIMEvent, in collectionID: PIMCollection.ID, for sourceID: PIMSource.ID
    ) throws -> (refused: [PIMOfflineWriteConflict], waiting: [PIMOfflineWriteOperation]) {
        try (
            refused: loadConflicts(for: sourceID).filter { $0.operation.payload.changes(event, in: collectionID) },
            waiting: loadPending(for: sourceID).filter { $0.payload.changes(event, in: collectionID) }
        )
    }

    /// The refused changes that are settled once the server has accepted `delete`, and those that wait behind them.
    ///
    /// Nothing is left of what they changed, so the delete does not wait until the user decides about them. Empty
    /// when no change was refused, or when one of them concerns something that the delete leaves in place. The
    /// delete then waits for its turn.
    /// - Parameter id: The queued delete. The changes behind it came later.
    func changesSettled(
        by delete: PIMOfflineWriteOperation.Payload, before id: UUID? = nil, for sourceID: PIMSource.ID
    ) throws -> [PIMOfflineWriteOperation] {
        // The server does not have the event under a temporary key.
        guard delete.targetProviderItemKey.map(PIMOfflineWriteOperation.isOfflinePendingKey) == false else { return [] }
        let refused = try loadConflicts(for: sourceID).map(\.operation).filter { $0.payload.changesSameEvent(as: delete) }
        let waiting = try loadPending(for: sourceID).prefix { $0.id != id }.filter { $0.payload.changesSameEvent(as: delete) }
        let older = refused + waiting
        return !refused.isEmpty && older.allSatisfy { delete.deletesTarget(of: $0.payload) } ? older : []
    }

    /// Drops the changes that a delete has settled.
    func settle(_ changes: [PIMOfflineWriteOperation], for sourceID: PIMSource.ID) {
        guard !changes.isEmpty else { return }
        let ids = Set(changes.map(\.id))
        dropConflicts(of: ids, for: sourceID)
        keepPending((pendingBySource[sourceID] ?? []).filter { !ids.contains($0.id) }, for: sourceID)
        changeBroadcaster.emit()
    }

    /// Goes first when a delete is done. If Brev stops before the rest is saved, the delete is sent again, which
    /// does no harm. The other way round, a refused change to a deleted event would be left.
    private func dropConflicts(of ids: Set<UUID>, for sourceID: PIMSource.ID) {
        let conflicts = conflictsBySource[sourceID] ?? []
        let left = conflicts.filter { !ids.contains($0.operation.id) }
        guard left.count != conflicts.count else { return }
        try? saveConflicts(left, for: sourceID)
        conflictsBySource[sourceID] = left
    }

    /// Pending writes for one source, in strict FIFO order.
    public func pendingWrites(
        for sourceID: PIMSource.ID
    ) async throws -> [PIMOfflineWriteOperation] {
        try loadPending(for: sourceID)
    }

    /// Pending writes across all known sources, optionally filtered by kind. A source whose queue
    /// files cannot be read right now is left out.
    public func allPendingWrites(
        kind: PIMSourceKind? = nil
    ) async throws -> [PIMOfflineWriteOperation] {
        var result: [PIMOfflineWriteOperation] = []
        for sourceID in knownSourceIDs() {
            guard let items = try? loadPending(for: sourceID) else { continue }
            if let kind {
                result.append(contentsOf: items.filter { $0.kind == kind })
            } else {
                result.append(contentsOf: items)
            }
        }
        return result.sorted { $0.createdAt < $1.createdAt }
    }

    /// Count of pending writes for one source.
    public func pendingWriteCount(for sourceID: PIMSource.ID) async throws -> Int {
        try loadPending(for: sourceID).count
    }

    /// Total count of pending writes across sources, optionally filtered by kind.
    public func totalPendingWriteCount(kind: PIMSourceKind? = nil) async throws -> Int {
        try await allPendingWrites(kind: kind).count
    }

    /// Local item IDs with at least one pending write waiting to sync.
    public func pendingItemIDs(kind: PIMSourceKind? = nil) async throws -> Set<String> {
        let items = try await allPendingWrites(kind: kind)
        return Set(items.map(\.localItemID))
    }

    /// Updates a stored pending operation in place (e.g., attempt count or last error).
    public func updatePendingWrite(_ operation: PIMOfflineWriteOperation) async throws {
        var list = try loadPending(for: operation.sourceID)
        guard let index = list.firstIndex(where: { $0.id == operation.id }) else {
            return
        }
        list[index] = operation
        try savePending(list, for: operation.sourceID)
        changeBroadcaster.emit()
    }

    /// Removes one pending operation from a source's queue.
    public func removePendingWrite(
        id: UUID,
        for sourceID: PIMSource.ID
    ) async throws {
        var list = try loadPending(for: sourceID)
        let before = list.count
        list.removeAll { $0.id == id }
        guard list.count != before else { return }
        try savePending(list, for: sourceID)
        changeBroadcaster.emit()
    }

    // MARK: - Conflict operations

    /// Records a replay conflict for `conflict.operation.sourceID`.
    public func recordConflict(_ conflict: PIMOfflineWriteConflict) async throws {
        let sourceID = conflict.operation.sourceID
        var list = try loadConflicts(for: sourceID)
        list.removeAll { $0.id == conflict.id || $0.operation.id == conflict.operation.id }
        list.append(conflict)
        try saveConflicts(list, for: sourceID)
        changeBroadcaster.emit()
    }

    /// Holds a create that may already be saved until the user has checked. Replay never sends it.
    func hold(_ operation: PIMOfflineWriteOperation, after error: any Error) async throws {
        try await recordConflict(PIMOfflineWriteConflict(
            operation: operation,
            reason: .outcomeUnknown,
            message: error.localizedDescription,
            detectedAt: now()
        ))
    }

    /// Surfaced conflicts for one source, newest first.
    public func conflicts(
        for sourceID: PIMSource.ID
    ) async throws -> [PIMOfflineWriteConflict] {
        try loadConflicts(for: sourceID)
            .sorted { $0.detectedAt > $1.detectedAt }
    }

    /// Surfaced conflicts across all known sources, optionally filtered by kind. A source whose
    /// queue files cannot be read right now is left out.
    public func allConflicts(
        kind: PIMSourceKind? = nil
    ) async throws -> [PIMOfflineWriteConflict] {
        var result: [PIMOfflineWriteConflict] = []
        for sourceID in knownSourceIDs() {
            guard let items = try? loadConflicts(for: sourceID) else { continue }
            if let kind {
                result.append(contentsOf: items.filter { $0.operation.kind == kind })
            } else {
                result.append(contentsOf: items)
            }
        }
        return result.sorted { $0.detectedAt > $1.detectedAt }
    }

    /// The waiting changes to an item that exists only because of `operation`. Without it they
    /// have nothing to change, so discarding its conflict drops them.
    public func dependents(of operation: PIMOfflineWriteOperation) throws -> [PIMOfflineWriteOperation] {
        guard operation.payload.createsItem else { return [] }
        var items: Set<String> = [operation.localItemID]
        return try loadPending(for: operation.sourceID).filter { candidate in
            guard candidate.depends(on: items) else { return false }
            items.insert(candidate.localItemID)
            return true
        }
    }

    /// Permanently discards a surfaced conflict (explicit user action). Discarding a create also
    /// drops the queued changes to that item, which have nothing left to change.
    public func discardConflict(
        id: UUID,
        for sourceID: PIMSource.ID
    ) async throws {
        var list = try loadConflicts(for: sourceID)
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        let operation = list.remove(at: index).operation
        // Drop the dependents first. Without the create they would be sent with no server identity.
        if operation.payload.createsItem {
            let dropped = try Set(dependents(of: operation).map(\.id))
            try savePending(loadPending(for: sourceID).filter { !dropped.contains($0.id) }, for: sourceID)
        }
        try saveConflicts(list, for: sourceID)
        changeBroadcaster.emit()
    }

    /// Retries against the latest synced ETag except for a cross-list task move.
    /// Its copy and cleanup must both refer to the original version.
    ///
    /// Other refused changes to the same event come along, so that the server gets all of them in order.
    @discardableResult
    public func requeueConflict(
        id: UUID,
        for sourceID: PIMSource.ID
    ) async throws -> PIMOfflineWriteOperation? {
        var conflicts = try loadConflicts(for: sourceID)
        guard let chosen = conflicts.first(where: { $0.id == id })?.operation else {
            return nil
        }
        var retried: [PIMOfflineWriteOperation] = []
        conflicts.removeAll { conflict in
            guard conflict.id == id || conflict.operation.payload.changesSameEvent(as: chosen.payload) else { return false }
            retried.append(conflict.operation)
            return true
        }
        for index in retried.indices {
            retried[index].resolveLatestPrecondition = !retried[index].isMoveCleanup && !retried[index].payload.isCrossItemMove
            retried[index].lastError = nil
            retried[index].attemptCount = 0
            retried[index].isSending = false
        }
        let previous = try loadPending(for: sourceID)
        var pending = previous
        // Later changes to the same event, or to a new item, may already be waiting for it.
        let position = pending.firstIndex { $0.payload.changesSameEvent(as: chosen.payload) } ?? (chosen.payload.createsItem
            ? pending.firstIndex { $0.depends(on: [chosen.localItemID]) }
            : Self.photoPosition(for: chosen, in: pending))
        pending.insert(contentsOf: retried, at: position ?? pending.endIndex)
        try savePending(pending, for: sourceID)
        do {
            try saveConflicts(conflicts, for: sourceID)
        } catch {
            keepPending(previous, for: sourceID)
            throw error
        }
        changeBroadcaster.emit()
        return retried.first { $0.id == chosen.id }
    }

    // MARK: - Source removal purge

    /// Purges all pending writes and conflicts for `sourceID` in memory and on
    /// disk. Called when a PIM source is removed.
    public func clearPendingWrites(for sourceID: PIMSource.ID) async throws {
        pendingBySource[sourceID] = []
        conflictsBySource[sourceID] = []
        loadedSources.insert(sourceID)
        unsavedPendingSources.remove(sourceID)
        if case .fileBacked = storage {
            let dir = queueDirectory(for: sourceID)
            if FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.removeItem(at: dir)
            }
        }
        changeBroadcaster.emit()
    }

    // MARK: - FIFO replay engine

    /// Replays all pending writes for `sourceID` in strict FIFO order using
    /// `executor`. Serialized per source so overlapping reconnect triggers
    /// cannot duplicate remote writes.
    @discardableResult
    public func replayPendingWrites(
        for sourceID: PIMSource.ID,
        executor: @Sendable (
            PIMOfflineWriteOperation,
            PIMOfflineWriteReplayContext
        ) async -> PIMOfflineWriteReplayOutcome
    ) async -> PIMOfflineWriteReplaySummary {
        guard replayingSourceIDs.insert(sourceID).inserted else {
            return PIMOfflineWriteReplaySummary()
        }
        defer { replayingSourceIDs.remove(sourceID) }

        // An answer from an earlier pass must reach the disk before anything else is sent.
        guard retryDates[sourceID].map({ $0 <= now() }) ?? true,
              let snapshot = try? loadPending(for: sourceID),
              (try? savePendingIfNeeded(for: sourceID)) != nil,
              !snapshot.isEmpty
        else {
            return PIMOfflineWriteReplaySummary()
        }

        struct ChainedState {
            var itemKey: String?
            var version: String?
            var canonicalTaskState: PIMOfflineChainedTaskState?
        }

        var summary = PIMOfflineWriteReplaySummary()
        var chainedByLocalID: [String: ChainedState] = [:]
        struct ScopedKey: Hashable {
            let kind: PIMSourceKind
            let collectionID: PIMCollection.ID?
            let key: String

            init(_ key: String, in payload: PIMOfflineWriteOperation.Payload) {
                kind = payload.kind
                collectionID = payload.targetCollectionID
                self.key = key
            }
        }
        var chainedByItemKey: [ScopedKey: ChainedState] = [:]
        var conflictedLocalIDs: Set<String> = []
        var mutated = false

        var snapshotIDs = ArraySlice(snapshot.map(\.id))
        replay: while let opID = snapshotIDs.popFirst() {
            // Reload the latest persisted copy so chained identity/ETag updates
            // from earlier operations are visible and concurrent source purges
            // stop replay immediately.
            let currentPending = (try? loadPending(for: sourceID)) ?? []
            guard let position = currentPending.firstIndex(where: { $0.id == opID }) else {
                // Another photo has taken its place, or the source is gone with its whole queue.
                continue
            }
            var op = currentPending[position]
            if op.isPhotoOnly, currentPending[..<position].contains(where: { Self.photoPosition(for: $0, in: [op]) != nil }) {
                // An edit to the contact came in during this pass. The photo follows it in the next one.
                continue
            }

            let settled = (try? changesSettled(by: op.payload, before: opID, for: sourceID)) ?? []
            let holding = ((try? loadConflicts(for: sourceID)) ?? []).filter(\.holdsLaterChanges).map(\.operation)
            if settled.isEmpty,
               (holding + currentPending[..<position]).contains(where: { $0.payload.changesSameEvent(as: op.payload) }) {
                // The user made this change on top of one that was refused, and decides about that one first. If
                // they chose Retry during this pass, both go in the next one.
                continue
            }

            let waitsForCreate = op.payload.targetProviderItemKey.map(PIMOfflineWriteOperation.isOfflinePendingKey) == true
                && ((try? loadConflicts(for: sourceID)) ?? []).contains { conflict in
                    ((try? dependents(of: conflict.operation)) ?? []).contains { $0.id == op.id }
                }
            if waitsForCreate {
                // The item has no server identity until the user resolves its create.
                continue
            }

            // A change to an event that has to wait was left out above.
            let hasConflictedDependency = op.kind != .calendar && (conflictedLocalIDs.contains(op.localItemID)
                || (op.originLocalItemID.map { conflictedLocalIDs.contains($0) } ?? false))
            if hasConflictedDependency {
                guard moveToConflicts(op, reason: .preconditionFailed, message: Self.earlierConflictMessage) else {
                    summary.deferredCount += 1
                    break replay
                }
                conflictedLocalIDs.insert(op.localItemID)
                summary.conflictCount += 1
                mutated = true
                continue
            }

            let byLocal = op.originLocalItemID.flatMap { chainedByLocalID[$0] }
                ?? chainedByLocalID[op.localItemID]
            let byKey = op.payload.targetProviderItemKey.flatMap { chainedByItemKey[ScopedKey($0, in: op.payload)] }
            let context = PIMOfflineWriteReplayContext(
                rekeyedItemKey: byLocal?.itemKey,
                // Every write to the item counts here, also one to an occurrence with a local ID of its own.
                updatedVersion: op.kind == .calendar && byKey != nil ? byKey?.version : byKey?.version ?? byLocal?.version,
                canonicalTaskState: byLocal?.canonicalTaskState ?? byKey?.canonicalTaskState,
                resolveLatestPrecondition: op.resolveLatestPrecondition
            )

            if op.payload.createsItem, !op.isSending {
                // Without this mark on disk, a crash after the request would send a second copy.
                var sending = op
                sending.isSending = true
                do {
                    try savePending(currentPending.map { $0.id == op.id ? sending : $0 }, for: sourceID)
                } catch {
                    summary.deferredCount += 1
                    break
                }
            }

            let outcome = await executor(op, context)
            // Re-check source purge after awaiting network.
            let afterPending = (try? loadPending(for: sourceID)) ?? []
            guard let current = afterPending.first(where: { $0.id == op.id }) else {
                // Another photo has taken its place meanwhile, or the source is gone with its whole queue.
                continue
            }
            // A photo choice can change while it is on its way.
            op.photoChange = current.photoChange
            op.mayHaveSentPhoto = current.mayHaveSentPhoto

            switch outcome {
            case .taskCopied(let original, let created):
                guard case .moveTaskCollection(_, _, let origin) = op.payload else { return summary }
                // Checkpoint before DELETE so a lost response or a restart cannot repeat the POST.
                var cleanup = PIMOfflineWriteOperation(
                    id: op.id, sourceID: sourceID, payload: .deleteTask(task: original, collection: origin),
                    localItemID: original.id, itemTitle: op.itemTitle, createdAt: op.createdAt
                )
                cleanup.isMoveCleanup = true
                guard completePendingAndPropagateWithoutBroadcast(
                    completed: op, newKey: created.providerItemKey, newVersion: created.providerVersion,
                    canonicalTaskState: PIMOfflineChainedTaskState(task: created), replacingWith: cleanup
                ) else {
                    summary.deferredCount += 1
                    return summary
                }
                snapshotIDs.insert(op.id, at: snapshotIDs.startIndex)
                mutated = true

            case .succeeded(let newKey, let newVersion, let canonicalTaskState):
                // Persist resolved server identities, ETags, and canonical task
                // fields into remaining dependent operations atomically alongside
                // removing `op`, so an interrupted replay pass, cache eviction, or
                // app restart never reverts to stale state.
                guard completePendingAndPropagateWithoutBroadcast(
                    completed: op,
                    newKey: newKey,
                    newVersion: newVersion,
                    canonicalTaskState: canonicalTaskState,
                    settling: settled
                ) else {
                    // Memory remembers the answer. The next pass writes it before it sends more.
                    summary.succeededCount += 1
                    mutated = true
                    break replay
                }
                let existingLocal = chainedByLocalID[op.localItemID]
                let resolvedKey = newKey ?? existingLocal?.itemKey
                let hasUnknownVersion = op.kind == .calendar && newKey != nil && newVersion == nil
                let resolvedVersion = hasUnknownVersion ? nil : newVersion ?? existingLocal?.version
                let resolvedTaskState = canonicalTaskState ?? existingLocal?.canonicalTaskState
                if resolvedKey != nil || resolvedVersion != nil || resolvedTaskState != nil {
                    let state = ChainedState(
                        itemKey: resolvedKey,
                        version: resolvedVersion,
                        canonicalTaskState: resolvedTaskState
                    )
                    chainedByLocalID[op.localItemID] = state
                    // A move connects its two identities through the explicit local ID chain.
                    if !op.payload.isCrossItemMove, let keyForMap = resolvedKey ?? op.payload.targetProviderItemKey {
                        chainedByItemKey[ScopedKey(keyForMap, in: op.payload)] = state
                    }
                }
                summary.succeededCount += 1
                mutated = true

            case .deferred(let errorMessage, let retryAfter):
                // An hour at most, so that a strange answer cannot stop the queue.
                if let retryAfter { retryDates[sourceID] = now().addingTimeInterval(min(retryAfter, 3600)) }
                op.attemptCount += 1
                op.lastError = errorMessage
                op.isSending = false
                keepPending(afterPending.map { $0.id == op.id ? op : $0 }, for: sourceID)
                summary.deferredCount += 1
                mutated = true
                // Preserve strict FIFO ordering: stop replaying this source
                // once connectivity drops again.
                if mutated { changeBroadcaster.emit() }
                return summary

            case .pausedForAuthentication(let errorMessage):
                op.lastError = errorMessage
                op.isSending = false
                keepPending(afterPending.map { $0.id == op.id ? op : $0 }, for: sourceID)
                summary.deferredCount += 1
                mutated = true
                if mutated { changeBroadcaster.emit() }
                return summary

            case .waiting:
                continue

            case .conflicted(let reason, let message):
                // The changes that the delete passed keep their place in front of it.
                let passed = settled.filter { change in afterPending.contains { $0.id == change.id } }
                guard moveToConflicts(op, reason: reason, message: message, after: passed) else {
                    summary.deferredCount += 1
                    break replay
                }
                conflictedLocalIDs.insert(op.localItemID)
                summary.conflictCount += passed.count + 1
                mutated = true
            }
        }

        if mutated {
            changeBroadcaster.emit()
        }
        return summary
    }

    /// Replays pending writes across every known source in deterministic source
    /// order.
    @discardableResult
    public func replayAllPendingWrites(
        executor: @Sendable (
            PIMOfflineWriteOperation,
            PIMOfflineWriteReplayContext
        ) async -> PIMOfflineWriteReplayOutcome
    ) async -> PIMOfflineWriteReplaySummary {
        var total = PIMOfflineWriteReplaySummary()
        for sourceID in knownSourceIDs() {
            let sub = await replayPendingWrites(for: sourceID, executor: executor)
            total.merge(sub)
        }
        return total
    }

    // MARK: - Persistence internals

    /// Returns `false` when only memory has the result so far.
    private func completePendingAndPropagateWithoutBroadcast(
        completed: PIMOfflineWriteOperation,
        newKey: String?,
        newVersion: String?,
        canonicalTaskState: PIMOfflineChainedTaskState?,
        replacingWith replacement: PIMOfflineWriteOperation? = nil,
        settling settled: [PIMOfflineWriteOperation] = []
    ) -> Bool {
        let settledIDs = Set(settled.map(\.id))
        dropConflicts(of: settledIDs, for: completed.sourceID)
        var list = (pendingBySource[completed.sourceID] ?? []).filter { !settledIDs.contains($0.id) }
        guard let position = list.firstIndex(where: { $0.id == completed.id }) else { return true }
        list.remove(at: position)
        if newKey != nil || newVersion != nil || canonicalTaskState != nil {
            let previousKey = completed.payload.targetProviderItemKey
            let effectiveKey = newKey ?? previousKey
            let isCrossItemMove = completed.payload.isCrossItemMove
            for index in list.indices {
                let candidate = list[index]
                let matchesLocalID = candidate.localItemID == completed.localItemID
                    && candidate.originLocalItemID == nil
                let matchesOriginID = candidate.originLocalItemID == completed.localItemID
                let matchesProviderKey: Bool = {
                    guard !isCrossItemMove,
                          candidate.payload.kind == completed.payload.kind,
                          candidate.payload.targetCollectionID == completed.payload.targetCollectionID,
                          let candidateKey = candidate.payload.targetProviderItemKey
                    else { return false }
                    if let previousKey, candidateKey == previousKey {
                        return true
                    }
                    if let effectiveKey, candidateKey == effectiveKey {
                        return true
                    }
                    return false
                }()
                if matchesLocalID || matchesOriginID || matchesProviderKey {
                    list[index] = candidate.applyingChainedIdentity(
                        itemKey: newKey,
                        version: newVersion,
                        canonicalTaskState: canonicalTaskState
                    )
                }
            }
        }
        if let replacement { list.insert(replacement, at: position) }
        return keepPending(list, for: completed.sourceID)
    }

    private static var earlierConflictMessage: String {
        String(
            localized:
            "This was also changed on the server while you were offline. Choose which version to keep first.",
            bundle: .module
        )
    }

    /// Returns `false`, with the operation still pending, when the conflict could not be saved.
    /// - Parameter earlier: Waiting changes from before the operation. They come along, in front of it.
    private func moveToConflicts(
        _ operation: PIMOfflineWriteOperation,
        reason: PIMOfflineWriteConflict.Reason,
        message: String,
        after earlier: [PIMOfflineWriteOperation] = []
    ) -> Bool {
        let sourceID = operation.sourceID
        guard let pending = try? loadPending(for: sourceID),
              var conflicts = try? loadConflicts(for: sourceID)
        else { return false }
        let moved = Set(earlier.map(\.id)).union([operation.id])
        conflicts.removeAll { moved.contains($0.operation.id) }
        conflicts += earlier.map {
            PIMOfflineWriteConflict(
                operation: $0, reason: .preconditionFailed, message: Self.earlierConflictMessage, detectedAt: now()
            )
        }
        conflicts.append(
            PIMOfflineWriteConflict(operation: operation, reason: reason, message: message, detectedAt: now())
        )
        guard (try? saveConflicts(conflicts, for: sourceID)) != nil else { return false }
        keepPending(pending.filter { !moved.contains($0.id) }, for: sourceID)
        return true
    }

    private func knownSourceIDs() -> [PIMSource.ID] {
        var ids = Set(pendingBySource.keys).union(conflictsBySource.keys)
        if case .fileBacked(let rootURL) = storage,
           let entries = try? FileManager.default.contentsOfDirectory(
               at: rootURL,
               includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
               options: [.skipsHiddenFiles]
           ) {
            for dir in entries {
                let values = try? dir.resourceValues(
                    forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
                )
                guard values?.isDirectory == true,
                      values?.isSymbolicLink != true
                else { continue }
                let queueDir = dir.appendingPathComponent("write-queue", isDirectory: true)
                if FileManager.default.fileExists(atPath: queueDir.path) {
                    ids.insert(dir.lastPathComponent)
                }
            }
        }
        return ids.sorted()
    }

    private func queueDirectory(for sourceID: PIMSource.ID) -> URL {
        switch storage {
        case .inMemory:
            URL(fileURLWithPath: "/dev/null")
        case .fileBacked(let rootURL):
            rootURL
                .appendingPathComponent(sourceID, isDirectory: true)
                .appendingPathComponent("write-queue", isDirectory: true)
        }
    }

    private func pendingFileURL(for sourceID: PIMSource.ID) -> URL {
        queueDirectory(for: sourceID).appendingPathComponent("pending.json")
    }

    private func conflictsFileURL(for sourceID: PIMSource.ID) -> URL {
        queueDirectory(for: sourceID).appendingPathComponent("conflicts.json")
    }

    private func loadPending(
        for sourceID: PIMSource.ID
    ) throws -> [PIMOfflineWriteOperation] {
        try loadIfNeeded(sourceID)
        return pendingBySource[sourceID] ?? []
    }

    private func loadConflicts(
        for sourceID: PIMSource.ID
    ) throws -> [PIMOfflineWriteConflict] {
        try loadIfNeeded(sourceID)
        return conflictsBySource[sourceID] ?? []
    }

    /// Reads both files or throws. A list that was not read must never replace its file.
    private func loadIfNeeded(_ sourceID: PIMSource.ID) throws {
        guard case .fileBacked = storage, !loadedSources.contains(sourceID) else { return }
        let saved = try Self.decodeLenient([PIMOfflineWriteOperation].self, from: pendingFileURL(for: sourceID))
        let conflicts = try Self.decodeLenient([PIMOfflineWriteConflict].self, from: conflictsFileURL(for: sourceID))
        // An interrupted move leaves the operation in both files. The conflict wins, since the
        // user can still retry it.
        var seen = Set(conflicts.map(\.operation.id))
        let pending = saved.filter { seen.insert($0.id).inserted }
        pendingBySource[sourceID] = pending
        conflictsBySource[sourceID] = conflicts
        loadedSources.insert(sourceID)
        if pending.count != saved.count { unsavedPendingSources.insert(sourceID) }
    }

    /// Changes the list in memory only once it is on disk.
    private func savePending(
        _ items: [PIMOfflineWriteOperation],
        for sourceID: PIMSource.ID
    ) throws {
        try write(items, to: pendingFileURL(for: sourceID), for: sourceID)
        pendingBySource[sourceID] = items
        unsavedPendingSources.remove(sourceID)
    }

    /// Keeps what has already happened on the server, even when the disk cannot record it yet.
    @discardableResult
    private func keepPending(_ items: [PIMOfflineWriteOperation], for sourceID: PIMSource.ID) -> Bool {
        pendingBySource[sourceID] = items
        unsavedPendingSources.insert(sourceID)
        return (try? savePendingIfNeeded(for: sourceID)) != nil
    }

    private func savePendingIfNeeded(for sourceID: PIMSource.ID) throws {
        guard unsavedPendingSources.contains(sourceID) else { return }
        try savePending(pendingBySource[sourceID] ?? [], for: sourceID)
    }

    private func saveConflicts(
        _ items: [PIMOfflineWriteConflict],
        for sourceID: PIMSource.ID
    ) throws {
        // Until the stale copy is gone from `pending.json`, only the conflict keeps it from being sent.
        try savePendingIfNeeded(for: sourceID)
        try write(items, to: conflictsFileURL(for: sourceID), for: sourceID)
        conflictsBySource[sourceID] = items
    }

    private func write(_ items: [some Encodable], to url: URL, for sourceID: PIMSource.ID) throws {
        guard case .fileBacked = storage else { return }
        try willChangeFile(url)
        if items.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            cleanupEmptyQueueDirectory(for: sourceID)
            return
        }
        let data = try JSONEncoder.pimOfflineQueue.encode(items)
        try Self.writeProtected(data, to: url)
    }

    private func cleanupEmptyQueueDirectory(for sourceID: PIMSource.ID) {
        let dir = queueDirectory(for: sourceID)
        if let contents = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
           contents.isEmpty {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Throws when the file exists but cannot be read, such as before the first unlock.
    private static func decodeLenient<T: Decodable>(
        _ type: [T].Type,
        from url: URL
    ) throws -> [T] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        if let decoded = try? JSONDecoder.pimOfflineQueue.decode([T].self, from: data) {
            return decoded
        }
        // One corrupt element must never brick the entire offline queue. The next save drops it, so
        // keep the original.
        try keepCopy(of: data, nextTo: url)
        let partial = (try? JSONDecoder.pimOfflineQueue.decode(
            [FailableQueueElement<T>].self,
            from: data
        )) ?? []
        return partial.compactMap(\.value)
    }

    private static func keepCopy(of data: Data, nextTo url: URL) throws {
        let name = url.deletingPathExtension().lastPathComponent
        var number = 1
        while true {
            let copy = url.deletingLastPathComponent().appendingPathComponent("\(name)-unreadable-\(number).json")
            guard FileManager.default.fileExists(atPath: copy.path) else {
                return try writeProtected(data, to: copy)
            }
            if (try? Data(contentsOf: copy)) == data { return }
            number += 1
        }
    }

    private static func writeProtected(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true
        )
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: dir.path
        )
        try data.write(
            to: url,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
        #else
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: url.path
        )
        #endif
    }
}

private struct FailableQueueElement<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: any Decoder) throws {
        value = try? decoder.singleValueContainer().decode(T.self)
    }
}

/// Fan-out of queue mutation ticks to any number of `AsyncStream` observers.
private final class PIMOfflineQueueChangeBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]

    func stream() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let token = UUID()
            lock.withLock {
                continuations[token] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                self?.unregister(token: token)
            }
        }
    }

    func emit() {
        let snapshot: [AsyncStream<Void>.Continuation] = lock.withLock {
            Array(continuations.values)
        }
        for continuation in snapshot {
            continuation.yield()
        }
    }

    private func unregister(token: UUID) {
        lock.withLock {
            _ = continuations.removeValue(forKey: token)
        }
    }
}

private extension JSONEncoder {
    static let pimOfflineQueue: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}

private extension JSONDecoder {
    static let pimOfflineQueue: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
