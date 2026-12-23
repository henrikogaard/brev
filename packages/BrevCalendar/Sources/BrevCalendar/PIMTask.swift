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

/// Lifecycle status shared by Google Tasks (`status`) and iCalendar
/// VTODO (`STATUS`) records (ADR-0072).
public enum PIMTaskStatus: String, Sendable, Hashable, Codable, CaseIterable {
    case needsAction
    case inProcess
    case completed
    case cancelled

    /// Maps a raw provider status token onto the shared vocabulary.
    /// Google reports needsAction/completed; VTODO adds IN-PROCESS and
    /// CANCELLED. Unknown values degrade to `needsAction` — the task
    /// still shows as open.
    public init(rawValue value: String?) {
        switch value?.lowercased() {
        case "in-process", "inprocess": self = .inProcess
        case "completed": self = .completed
        case "cancelled": self = .cancelled
        default: self = .needsAction
        }
    }
}

/// A provider-neutral cached task (ADR-0072 task contract, #12).
///
/// One record per provider item: a Google task or a VTODO component.
/// Task lists are `PIMCollection` records with kind `.tasks` — a
/// Google tasklist or a CalDAV calendar that advertises VTODO support.
/// Ordering, parent links and links are capability fields: providers
/// that do not offer them leave the values nil rather than imitating
/// them. `rawPayload` keeps the adapter-owned representation (ICS
/// text or Google JSON) so provider fields survive refreshes and later
/// edits untouched by the shared model (R4).
public struct PIMTask: Sendable, Hashable, Codable, Identifiable {
    public typealias ID = String

    /// Stable record ID: collection ID plus provider item key.
    public let id: ID
    public let sourceID: PIMSource.ID
    public let collectionID: PIMCollection.ID
    /// Provider-side item key: absolute DAV href or Google task ID.
    public var providerItemKey: String
    /// Provider version for conflict-aware edits (ETag / Google etag).
    public var providerVersion: String?
    /// iCalendar UID / Google task identity across providers.
    public var uid: String?
    /// The occurrence this record replaces in a repeating CalDAV task (`RECURRENCE-ID`).
    /// The series and its changed occurrences share one resource, and so one `id` and `uid`.
    public var recurrenceID: Date?
    public var title: String?
    public var notes: String?
    /// Due date. Google reports a date-only value; VTODO DUE may carry
    /// a time (`dueIsDateOnly == false`) or a floating calendar date
    /// (`dueIsDateOnly == true`, stored at UTC midnight).
    public var due: Date?
    /// True when `due` represents a floating calendar date (e.g. VTODO
    /// `DUE;VALUE=DATE:...` or a Google Tasks due date) stored at UTC
    /// midnight rather than a specific instant in time.
    public var dueIsDateOnly: Bool {
        didSet { hasExplicitDueFormat = true }
    }

    /// True once `dueIsDateOnly` has been explicitly set or decoded from a
    /// record that carried the key; prevents legacy `rawPayload` fallback from
    /// overriding an explicit conversion from floating to timed at the same instant.
    private var hasExplicitDueFormat = false
    /// When the task was completed; presence implies completion.
    public var completedAt: Date?
    public var status: PIMTaskStatus
    /// Provider ordering hint: Google `position` or VTODO
    /// `X-APPLE-SORT-ORDER`. nil when the provider does not order.
    public var position: String?
    /// Parent task identity: Google `parent` task ID or VTODO
    /// `RELATED-TO;RELTYPE=PARENT` UID. nil for top-level tasks.
    public var parentKey: String?
    /// Links attached to the task: Google `links[].link` or VTODO
    /// `URL`/`ATTACH` values.
    public var links: [String]
    /// Adapter-owned provider payload for round-trip preservation.
    /// Never shown in views.
    public var rawPayload: String?
    /// Provider-reported modification time (LAST-MODIFIED / updated).
    public var providerUpdatedAt: Date?
    /// When Brev wrote this record into the cache.
    public var syncedAt: Date

    public init(
        id: ID,
        sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID,
        providerItemKey: String,
        providerVersion: String? = nil,
        uid: String? = nil,
        recurrenceID: Date? = nil,
        title: String? = nil,
        notes: String? = nil,
        due: Date? = nil,
        dueIsDateOnly: Bool = false,
        completedAt: Date? = nil,
        status: PIMTaskStatus = .needsAction,
        position: String? = nil,
        parentKey: String? = nil,
        links: [String] = [],
        rawPayload: String? = nil,
        providerUpdatedAt: Date? = nil,
        syncedAt: Date = Date()
    ) {
        self.id = id
        self.sourceID = sourceID
        self.collectionID = collectionID
        self.providerItemKey = providerItemKey
        self.providerVersion = providerVersion
        self.uid = uid
        self.recurrenceID = recurrenceID
        self.title = title
        self.notes = notes
        self.due = due
        self.dueIsDateOnly = dueIsDateOnly
        self.completedAt = completedAt
        self.status = status
        self.position = position
        self.parentKey = parentKey
        self.links = links
        self.rawPayload = rawPayload
        self.providerUpdatedAt = providerUpdatedAt
        self.syncedAt = syncedAt
    }

    /// Composes the stable record ID for a provider item key.
    public static func makeID(
        collectionID: PIMCollection.ID,
        providerItemKey: String
    ) -> ID {
        "\(collectionID)|\(providerItemKey)"
    }

    /// True when the task is done: completed or cancelled.
    public var isCompleted: Bool {
        status == .completed || status == .cancelled || completedAt != nil
    }

    /// Whether the task stands for a whole repeating task, so that deleting it deletes every
    /// occurrence, also those with changes of their own.
    public var isRepeatingSeries: Bool {
        guard recurrenceID == nil, let rawPayload, let object = PIMICSComponent(calendar: rawPayload) else { return false }
        let tasks = object.indices(of: "VTODO").compactMap { object[$0] }
        return tasks.count > 1 || tasks.contains { !$0.lines("RRULE").isEmpty || !$0.lines("RDATE").isEmpty }
    }

    /// True when `due` should be interpreted as a floating UTC calendar date
    /// rather than an exact instant. Checks the explicit `dueIsDateOnly` flag
    /// first and falls back to inspecting `rawPayload` only for legacy records
    /// without an explicitly resolved format.
    public var isDueDateOnly: Bool {
        guard let due else { return false }
        if dueIsDateOnly { return true }
        if hasExplicitDueFormat { return false }
        guard let rawPayload, !rawPayload.isEmpty else { return false }
        let trimmed = rawPayload.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("BEGIN:VTODO") {
            let parsedTasks = ICSParser.parseTasks(from: rawPayload)
            if let uid, let match = parsedTasks.first(where: { $0.uid == uid }) {
                return match.dueIsDateOnly && match.due == due
            }
            if parsedTasks.count == 1, let single = parsedTasks.first {
                return single.dueIsDateOnly && single.due == due
            }
            return parsedTasks.contains { $0.dueIsDateOnly && $0.due == due }
        }
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let item = try? JSONDecoder().decode(GoogleTaskSync.TaskItem.self, from: data),
           let parsedDue = GoogleTaskSync.parseRFC3339(item.due),
           parsedDue == due {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
            let parts = utc.dateComponents([.hour, .minute, .second], from: parsedDue)
            return parts.hour == 0 && parts.minute == 0 && parts.second == 0
        }
        return false
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case sourceID
        case collectionID
        case providerItemKey
        case providerVersion
        case uid
        case recurrenceID
        case title
        case notes
        case due
        case dueIsDateOnly
        case completedAt
        case status
        case position
        case parentKey
        case links
        case rawPayload
        case providerUpdatedAt
        case syncedAt
        /// The zone that times without one were read in.
        case localTimeZone
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(ID.self, forKey: .id)
        sourceID = try container.decode(PIMSource.ID.self, forKey: .sourceID)
        collectionID = try container.decode(PIMCollection.ID.self, forKey: .collectionID)
        providerItemKey = try container.decode(String.self, forKey: .providerItemKey)
        providerVersion = try container.decodeIfPresent(String.self, forKey: .providerVersion)
        uid = try container.decodeIfPresent(String.self, forKey: .uid)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        due = try container.decodeIfPresent(Date.self, forKey: .due)
        let decodedDueIsDateOnly = try container.decodeIfPresent(Bool.self, forKey: .dueIsDateOnly)
        dueIsDateOnly = decodedDueIsDateOnly ?? false
        hasExplicitDueFormat = decodedDueIsDateOnly != nil
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        status = try container.decode(PIMTaskStatus.self, forKey: .status)
        position = try container.decodeIfPresent(String.self, forKey: .position)
        parentKey = try container.decodeIfPresent(String.self, forKey: .parentKey)
        links = try container.decode([String].self, forKey: .links)
        rawPayload = try container.decodeIfPresent(String.self, forKey: .rawPayload)
        providerUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .providerUpdatedAt)
        syncedAt = try container.decode(Date.self, forKey: .syncedAt)
        recurrenceID = try container.decodeIfPresent(Date.self, forKey: .recurrenceID)
        if !container.contains(.recurrenceID) { recurrenceID = recurrenceIDFromPayload }
        if let name = try container.decodeIfPresent(String.self, forKey: .localTimeZone),
           name != ICSParser.localTimeZone.identifier, let zone = TimeZone(identifier: name) {
            moveLocalTimes(from: zone)
        }
    }

    /// A time without a zone follows the device. A record from before the device moved would otherwise name
    /// an occurrence that its payload no longer has, and a due time that looks edited.
    private mutating func moveLocalTimes(from zone: TimeZone) {
        guard let rawPayload, rawPayload.contains("BEGIN:VTODO") else { return }
        let before = ICSParser.parseTasks(from: rawPayload, localTimeZone: zone)
        guard let index = PIMTaskICSWriter.editedComponent(for: self, in: before) else { return }
        let now = ICSParser.parseTasks(from: rawPayload)[index]
        recurrenceID = now.recurrenceID ?? recurrenceID
        guard let due, !isDueDateOnly, now.due != before[index].due else { return }
        // The due time may be an edit that waits in the queue. It keeps its time of day too.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let clock = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: due)
        calendar.timeZone = ICSParser.localTimeZone
        self.due = calendar.date(from: clock) ?? due
    }

    /// Records cached before `recurrenceID` was stored still have the values they were read with,
    /// so those identify the occurrence.
    private var recurrenceIDFromPayload: Date? {
        guard let rawPayload, rawPayload.contains("RECURRENCE-ID") else { return nil }
        let components = ICSParser.parseTasks(from: rawPayload)
        return PIMTaskICSWriter.closestComponent(to: self, in: components, among: components.indices)
            .flatMap { components[$0].recurrenceID }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sourceID, forKey: .sourceID)
        try container.encode(collectionID, forKey: .collectionID)
        try container.encode(providerItemKey, forKey: .providerItemKey)
        try container.encodeIfPresent(providerVersion, forKey: .providerVersion)
        try container.encodeIfPresent(uid, forKey: .uid)
        // Written even when empty, which sets a series apart from a record without this key.
        try container.encode(recurrenceID, forKey: .recurrenceID)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(notes, forKey: .notes)
        try container.encodeIfPresent(due, forKey: .due)
        try container.encode(isDueDateOnly, forKey: .dueIsDateOnly)
        try container.encodeIfPresent(completedAt, forKey: .completedAt)
        try container.encode(status, forKey: .status)
        try container.encodeIfPresent(position, forKey: .position)
        try container.encodeIfPresent(parentKey, forKey: .parentKey)
        try container.encode(links, forKey: .links)
        try container.encodeIfPresent(rawPayload, forKey: .rawPayload)
        try container.encodeIfPresent(providerUpdatedAt, forKey: .providerUpdatedAt)
        try container.encode(syncedAt, forKey: .syncedAt)
        try container.encode(ICSParser.localTimeZone.identifier, forKey: .localTimeZone)
    }

    public static func == (lhs: PIMTask, rhs: PIMTask) -> Bool {
        lhs.id == rhs.id
            && lhs.sourceID == rhs.sourceID
            && lhs.collectionID == rhs.collectionID
            && lhs.providerItemKey == rhs.providerItemKey
            && lhs.providerVersion == rhs.providerVersion
            && lhs.uid == rhs.uid
            && lhs.recurrenceID == rhs.recurrenceID
            && lhs.title == rhs.title
            && lhs.notes == rhs.notes
            && lhs.due == rhs.due
            && lhs.isDueDateOnly == rhs.isDueDateOnly
            && lhs.completedAt == rhs.completedAt
            && lhs.status == rhs.status
            && lhs.position == rhs.position
            && lhs.parentKey == rhs.parentKey
            && lhs.links == rhs.links
            && lhs.rawPayload == rhs.rawPayload
            && lhs.providerUpdatedAt == rhs.providerUpdatedAt
            && lhs.syncedAt == rhs.syncedAt
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(sourceID)
        hasher.combine(collectionID)
        hasher.combine(providerItemKey)
        hasher.combine(providerVersion)
        hasher.combine(uid)
        hasher.combine(recurrenceID)
        hasher.combine(title)
        hasher.combine(notes)
        hasher.combine(due)
        hasher.combine(isDueDateOnly)
        hasher.combine(completedAt)
        hasher.combine(status)
        hasher.combine(position)
        hasher.combine(parentKey)
        hasher.combine(links)
        hasher.combine(rawPayload)
        hasher.combine(providerUpdatedAt)
        hasher.combine(syncedAt)
    }
}

public extension Notification.Name {
    /// Posted when cached PIM tasks change (sync commit, task create/update/delete/completion,
    /// collection visibility change, or tasks source lifecycle change) so open briefing surfaces refresh.
    static let pimTasksCacheDidChange = Notification.Name("pim.tasksCacheDidChange")
}

/// Persistence for the cached task set of a task source (ADR-0072).
public protocol PIMTaskStore: Sendable {
    /// Cached tasks for one collection, in stored order.
    func tasks(
        for sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) async throws -> [PIMTask]
    /// Cached tasks across every collection of a source.
    func tasks(for sourceID: PIMSource.ID) async throws -> [PIMTask]
    /// Replaces one collection's task set atomically. Called only after
    /// a complete sync generation committed (ADR-0072 sync rule 1).
    func saveTasks(
        _ tasks: [PIMTask],
        for sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) async throws
    /// Removes one collection's tasks. Missing data is not an error.
    func deleteTasks(
        for sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) async throws
}

/// Task cache failures that are not source-setup errors.
public enum PIMTaskStoreError: Error, Sendable {
    /// The on-disk cache file could not be decoded.
    case unreadableStore
}

/// JSON-file-backed PIMTaskStore.
///
/// Each collection's tasks live in a file inside the source's cache
/// directory owned by FilePIMSourceLocalDataStore, so the ADR-0072
/// removal contract applies without extra wiring.
public actor JSONPIMTaskStore: PIMTaskStore {
    private let localDataStore: FilePIMSourceLocalDataStore
    private var cache: [String: [PIMTask]] = [:]

    /// - Parameter localDataStore: The per-source local-data layout owner.
    public init(localDataStore: FilePIMSourceLocalDataStore) {
        self.localDataStore = localDataStore
    }

    public func tasks(
        for sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) async throws -> [PIMTask] {
        try load(sourceID: sourceID, collectionID: collectionID)
    }

    public func tasks(for sourceID: PIMSource.ID) async throws -> [PIMTask] {
        let directory = tasksDirectory(for: sourceID)
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(
                atPath: directory.path
            )
        } catch where isPIMStoreMissingPathError(error) {
            return []
        }
        var all: [PIMTask] = []
        for name in names where name.hasSuffix(".json") {
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            guard let records = try? JSONDecoder.pimTaskStore.decode(
                [PIMTask].self,
                from: data
            ) else {
                throw PIMTaskStoreError.unreadableStore
            }
            all.append(contentsOf: records)
        }
        return all
    }

    public func saveTasks(
        _ tasks: [PIMTask],
        for sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) async throws {
        let url = fileURL(for: sourceID, collectionID: collectionID)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder.pimTaskStore.encode(tasks)
        try data.write(to: url, options: .atomic)
        cache[cacheKey(sourceID: sourceID, collectionID: collectionID)] = tasks
        NotificationCenter.default.post(name: .pimTasksCacheDidChange, object: nil)
    }

    public func deleteTasks(
        for sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) async throws {
        let url = fileURL(for: sourceID, collectionID: collectionID)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        cache[cacheKey(sourceID: sourceID, collectionID: collectionID)] = nil
        NotificationCenter.default.post(name: .pimTasksCacheDidChange, object: nil)
    }

    /// The tasks file location inside the source's cache directory.
    public func fileURL(
        for sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) -> URL {
        tasksDirectory(for: sourceID)
            .appendingPathComponent("\(Self.fileName(for: collectionID)).json")
    }

    private func tasksDirectory(for sourceID: PIMSource.ID) -> URL {
        localDataStore
            .cacheDirectory(for: sourceID)
            .appendingPathComponent("tasks", isDirectory: true)
    }

    /// Filesystem-safe deterministic name for a collection ID. Base64-url
    /// encoding keeps arbitrary provider keys collision-free.
    static func fileName(for collectionID: PIMCollection.ID) -> String {
        Data(collectionID.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func cacheKey(
        sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) -> String {
        "\(sourceID)|\(collectionID)"
    }

    private func load(
        sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) throws -> [PIMTask] {
        let key = cacheKey(sourceID: sourceID, collectionID: collectionID)
        if let cached = cache[key] { return cached }
        let url = fileURL(for: sourceID, collectionID: collectionID)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch where isPIMStoreMissingPathError(error) {
            cache[key] = []
            return []
        }
        guard let records = try? JSONDecoder.pimTaskStore.decode(
            [PIMTask].self,
            from: data
        ) else {
            throw PIMTaskStoreError.unreadableStore
        }
        cache[key] = records
        return records
    }
}

private extension JSONEncoder {
    static let pimTaskStore: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}

private extension JSONDecoder {
    static let pimTaskStore: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
