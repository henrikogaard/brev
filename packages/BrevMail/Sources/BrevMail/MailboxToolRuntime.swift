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

import BrevAI
import BrevBackend
import BrevCalendar
import BrevDesign
import BrevSettings
import CryptoKit
import Foundation

/// Execution scope enforcing strict permission boundaries between Brev's built-in assistant
/// and external MCP/ACP agents.
public enum MailboxToolCallerScope: Equatable, Sendable {
    /// First-party Assistant / Mailbox Chat inside Brev. `nil` account set allows all visible accounts.
    case builtInAssistant(allowedAccountIDs: Set<String>? = nil)
    /// External local MCP or ACP harness gated by device-local `AgentAccessSettings`.
    case externalAgent(settings: AgentAccessSettings)
}

/// Errors returned by `MailboxToolRuntime` operations.
public enum MailboxToolError: Error, LocalizedError, Equatable, Sendable {
    case disabled(String)
    case accountUnavailable
    case scopeNotPermitted(String)
    case invalidArgument(String)
    case excludedFolder(String)
    case messageNotFound
    case bodyNotCached
    case folderNotFound(String)
    case confirmationRequired(expectedPhrase: String)
    case operationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .disabled(let message): message
        case .accountUnavailable: String(localized: "This account is no longer in Brev.", bundle: .module)
        case .scopeNotPermitted(let message): message
        case .invalidArgument(let message): message
        case .excludedFolder(let message): message
        case .messageNotFound: String(localized: "This message is no longer in Brev.", bundle: .module)
        case .bodyNotCached: String(localized: "Brev hasn't downloaded the text of this message yet.", bundle: .module)
        case .folderNotFound(let name): String(localized: "There is no folder named “\(name)”.", bundle: .module)
        case .confirmationRequired(let phrase): String(localized: "Type \(phrase) to confirm.", bundle: .module)
        case .operationFailed(let message): message
        }
    }
}

/// Immutable cache-only snapshot of local Calendar and Tasks data used by `MailboxToolRuntime`.
public struct MailboxToolCalendarSnapshot: Equatable, Sendable {
    public let events: [PIMEvent]
    public let tasks: [PIMTask]
    public let calendarNamesByCollectionID: [PIMCollection.ID: String]
    public let taskListNamesByCollectionID: [PIMCollection.ID: String]
    public let userEmails: Set<String>
    /// Number of calendar sources whose visibility index or event cache could not be read.
    public let unreadableCalendarSourceCount: Int
    /// Number of task sources whose visibility index or task cache could not be read.
    public let unreadableTaskSourceCount: Int

    /// Empty calendar/tasks snapshot when no PIM sources are connected.
    public static let empty = MailboxToolCalendarSnapshot()

    /// Creates a cached calendar/tasks snapshot.
    public init(
        events: [PIMEvent] = [],
        tasks: [PIMTask] = [],
        calendarNamesByCollectionID: [PIMCollection.ID: String] = [:],
        taskListNamesByCollectionID: [PIMCollection.ID: String] = [:],
        userEmails: Set<String> = [],
        unreadableCalendarSourceCount: Int = 0,
        unreadableTaskSourceCount: Int = 0
    ) {
        self.events = events
        self.tasks = tasks
        self.calendarNamesByCollectionID = calendarNamesByCollectionID
        self.taskListNamesByCollectionID = taskListNamesByCollectionID
        self.userEmails = userEmails
        self.unreadableCalendarSourceCount = max(0, unreadableCalendarSourceCount)
        self.unreadableTaskSourceCount = max(0, unreadableTaskSourceCount)
    }

    /// Reads already-cached local PIM events and tasks across connected sources with zero network calls.
    public static func loadCached(
        coordinator: PIMSourceCoordinator?,
        collectionService: PIMCollectionService?,
        eventSyncService: PIMEventSyncService?,
        taskSyncService: PIMTaskSyncService?,
        userEmails: Set<String>
    ) async -> MailboxToolCalendarSnapshot {
        guard let coordinator else {
            return MailboxToolCalendarSnapshot(userEmails: userEmails)
        }
        let sources: [PIMSource]
        do {
            sources = try await coordinator.allSources()
        } catch {
            return MailboxToolCalendarSnapshot(
                userEmails: userEmails,
                unreadableCalendarSourceCount: 1,
                unreadableTaskSourceCount: 1
            )
        }
        guard let collectionService else {
            return MailboxToolCalendarSnapshot(
                userEmails: userEmails,
                unreadableCalendarSourceCount: sources.filter { $0.kind == .calendar }.count,
                unreadableTaskSourceCount: sources.filter { $0.kind == .tasks }.count
            )
        }

        var allEvents: [PIMEvent] = []
        var allTasks: [PIMTask] = []
        var calendarNames: [PIMCollection.ID: String] = [:]
        var taskListNames: [PIMCollection.ID: String] = [:]
        var unreadableCalendarSources = 0
        var unreadableTaskSources = 0

        for source in sources {
            let collections: [PIMCollection]
            do {
                collections = try await collectionService.collections(for: source.id)
            } catch {
                // Fail closed for this source when its collection visibility index
                // cannot be read so hidden calendars/task lists never leak cached items,
                // while preserving evidence of incomplete calendar/task coverage.
                if source.kind == .calendar {
                    unreadableCalendarSources += 1
                } else if source.kind == .tasks {
                    unreadableTaskSources += 1
                }
                continue
            }
            var hiddenCollectionIDs = Set<PIMCollection.ID>()
            for collection in collections {
                // Match Calendar and Tasks browsing: hidden collections retain stale
                // cached items by design and must never reappear in assistant surfaces.
                if !collection.isVisible {
                    hiddenCollectionIDs.insert(collection.id)
                    continue
                }
                switch collection.kind {
                case .calendar:
                    calendarNames[collection.id] = collection.displayName
                case .tasks:
                    taskListNames[collection.id] = collection.displayName
                case .contacts:
                    break
                }
            }
            if source.kind == .calendar {
                if let eventSyncService {
                    do {
                        let events = try await eventSyncService.events(for: source.id)
                        allEvents.append(contentsOf: events.filter { !hiddenCollectionIDs.contains($0.collectionID) })
                    } catch {
                        unreadableCalendarSources += 1
                    }
                } else {
                    unreadableCalendarSources += 1
                }
            }
            if source.kind == .tasks {
                if let taskSyncService {
                    do {
                        let tasks = try await taskSyncService.tasks(for: source.id)
                        allTasks.append(contentsOf: tasks.filter { !hiddenCollectionIDs.contains($0.collectionID) })
                    } catch {
                        unreadableTaskSources += 1
                    }
                } else {
                    unreadableTaskSources += 1
                }
            }
        }
        return MailboxToolCalendarSnapshot(
            events: allEvents,
            tasks: allTasks,
            calendarNamesByCollectionID: calendarNames,
            taskListNamesByCollectionID: taskListNames,
            userEmails: userEmails,
            unreadableCalendarSourceCount: unreadableCalendarSources,
            unreadableTaskSourceCount: unreadableTaskSources
        )
    }
}

/// Structured cache-only search parameters for `MailboxToolRuntime.searchMessages`.
public struct MailboxToolSearchFilter: Equatable, Sendable {
    public var query: String
    public var from: String?
    /// When set, requires an exact normalized `header.from.email` match (used for sender-scoped chats).
    public var exactFromEmail: String?
    /// Restrict results to the chat boundary before ranking and truncation.
    public var mailScope: AIAgentMailScope?
    public var to: String?
    public var subject: String?
    public var folderID: String?
    public var after: Date?
    public var before: Date?
    public var isUnread: Bool?
    public var isFlagged: Bool?
    public var hasAttachments: Bool?
    public var limit: Int
    /// When `true` (default), fuses lexical cache search with offline on-device semantic similarity via RRF.
    public var enableSemanticRerank: Bool

    /// Creates a structured cache-only message search filter.
    public init(
        query: String = "",
        from: String? = nil,
        exactFromEmail: String? = nil,
        mailScope: AIAgentMailScope? = nil,
        to: String? = nil,
        subject: String? = nil,
        folderID: String? = nil,
        after: Date? = nil,
        before: Date? = nil,
        isUnread: Bool? = nil,
        isFlagged: Bool? = nil,
        hasAttachments: Bool? = nil,
        limit: Int = 20,
        enableSemanticRerank: Bool = true
    ) {
        self.query = query
        self.from = from
        self.exactFromEmail = exactFromEmail
        self.mailScope = mailScope
        self.to = to
        self.subject = subject
        self.folderID = folderID
        self.after = after
        self.before = before
        self.isUnread = isUnread
        self.isFlagged = isFlagged
        self.hasAttachments = hasAttachments
        self.limit = limit
        self.enableSemanticRerank = enableSemanticRerank
    }
}

/// One redacted, size-bounded attachment text excerpt returned by `readAttachmentText`.
public struct MailboxToolAttachmentTextExcerpt: Identifiable, Equatable, Hashable, Sendable, Codable {
    public var id: String { "\(messageID)|\(attachmentID)" }
    public let messageID: String
    public let attachmentID: String
    public let filename: String
    public let excerpt: String
    public let truncated: Bool

    /// Creates a filename-cited attachment text excerpt.
    public init(
        messageID: String,
        attachmentID: String,
        filename: String,
        excerpt: String,
        truncated: Bool
    ) {
        self.messageID = messageID
        self.attachmentID = attachmentID
        self.filename = filename
        self.excerpt = excerpt
        self.truncated = truncated
    }
}

/// Summary of one visible mail account returned by `listAccounts`.
public struct MailboxToolAccountSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let emailAddress: String?
}

/// Summary of one mailbox folder returned by `listFolders`.
public struct MailboxToolFolderSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let role: FolderRole
    public let unreadCount: Int
}

/// Local cache coverage report for one account so assistants can distinguish partial caches from empty mailboxes.
public struct MailboxToolCacheCoverage: Equatable, Sendable {
    public struct FolderCoverage: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let role: FolderRole
        public let isIncomplete: Bool
    }

    public let accountID: String
    public let retryAvailableAt: Date?
    public let folders: [FolderCoverage]

    /// `true` if any visible folder reports an incomplete local cache.
    public var hasIncompleteFolders: Bool {
        folders.contains(where: \.isIncomplete)
    }
}

/// Redacted header summary returned by `searchMessages`.
public struct MailboxToolMessageSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let threadID: String
    public let folderID: String
    public let from: String
    /// Normalized complete sender email address for exact scope enforcement.
    public let fromEmail: String
    public let to: [String]
    public let subject: String
    public let snippet: String
    public let date: Date
    public let isRead: Bool
    public let isFlagged: Bool
    public let hasAttachments: Bool

    /// Creates a redacted message header summary.
    public init(
        id: String,
        threadID: String,
        folderID: String,
        from: String,
        fromEmail: String = "",
        to: [String],
        subject: String,
        snippet: String,
        date: Date,
        isRead: Bool,
        isFlagged: Bool,
        hasAttachments: Bool
    ) {
        self.id = id
        self.threadID = threadID
        self.folderID = folderID
        self.from = from
        self.fromEmail = fromEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.to = to
        self.subject = subject
        self.snippet = snippet
        self.date = date
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.hasAttachments = hasAttachments
    }
}

/// Bounded result set returned by `searchMessages`.
public struct MailboxToolSearchResult: Equatable, Sendable {
    public let messages: [MailboxToolMessageSummary]
    public let truncated: Bool
}

/// Attachment metadata exposed by `readMessage` and `readThread`.
public struct MailboxToolAttachmentSummary: Equatable, Sendable {
    public let name: String
    public let mimeType: String
    public let sizeBytes: Int
}

/// Redacted, bounded plain-text message detail returned by `readMessage`.
public struct MailboxToolMessageDetail: Identifiable, Equatable, Sendable {
    public let id: String
    public let threadID: String
    public let folderID: String
    public let from: String
    /// Normalized complete sender email address for exact scope enforcement.
    public let fromEmail: String
    public let to: [String]
    public let cc: [String]
    public let subject: String
    public let date: Date
    public let bodyText: String
    public let isBodyTruncated: Bool
    public let attachments: [MailboxToolAttachmentSummary]

    /// Creates a redacted, bounded message detail.
    public init(
        id: String,
        threadID: String,
        folderID: String,
        from: String,
        fromEmail: String = "",
        to: [String],
        cc: [String],
        subject: String,
        date: Date,
        bodyText: String,
        isBodyTruncated: Bool,
        attachments: [MailboxToolAttachmentSummary]
    ) {
        self.id = id
        self.threadID = threadID
        self.folderID = folderID
        self.from = from
        self.fromEmail = fromEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.to = to
        self.cc = cc
        self.subject = subject
        self.date = date
        self.bodyText = bodyText
        self.isBodyTruncated = isBodyTruncated
        self.attachments = attachments
    }
}

/// Chronological cached conversation returned by `readThread`.
public struct MailboxToolThreadDetail: Equatable, Sendable {
    public let accountID: String
    public let anchorMessageID: String
    public let messages: [MailboxToolMessageDetail]
    public let omittedMessageCount: Int
}

/// Local contact search result returned by `lookupContact`.
public struct MailboxToolContactSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String?
    public let email: String
    public let sourceLabel: String?
}

/// Preview of cached messages matching a sender or domain for inbox cleanup workflows.
public struct MailboxToolSenderCleanupPreview: Equatable, Sendable {
    public let accountID: String
    public let matchedSenderEmail: String?
    public let matchedSenderDomain: String?
    public let totalCount: Int
    public let messageIDs: [MessageHeader.ID]
    public let folderCounts: [String: Int]
    public let sampleMessages: [MailboxToolMessageSummary]
    public let canBlockSender: Bool
    public let hasSpamFolder: Bool
    public let hasTrashFolder: Bool
    public let unsubscribeOptions: ListUnsubscribeOptions?
}

/// Supported cleanup operations staged by `planCleanup`.
public enum MailboxToolCleanupMode: String, Codable, Equatable, Sendable {
    case moveToSpam
    case moveToTrash
    case archive
    case deletePermanently

    /// Whether this cleanup operation can be reversed via `UndoQueue` / folder move.
    public var isReversible: Bool {
        self != .deletePermanently
    }

    /// Only permanent deletion requires typing an explicit confirmation phrase.
    public var requiresTypedConfirmation: Bool {
        self == .deletePermanently
    }
}

/// Snapshot of a matched message's state before a staged cleanup executes.
public struct MailboxToolMatchedMessageState: Equatable, Identifiable, Sendable {
    public let id: MessageHeader.ID
    public let folderID: Folder.ID
    public let isRead: Bool
    public let isFlagged: Bool

    /// Creates a matched-message snapshot from a local message header.
    public init(header: MessageHeader) {
        id = header.id
        folderID = header.folderID
        isRead = header.isRead
        isFlagged = header.isFlagged
    }
}

/// Reviewed cleanup plan targeting exact locally matched messages before execution.
public struct MailboxToolCleanupPlan: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let accountID: String
    public let mode: MailboxToolCleanupMode
    public let senderEmail: String?
    public let senderDomain: String?
    public let targetFolder: Folder?
    public let matchedStates: [MailboxToolMatchedMessageState]
    public let folderCounts: [String: Int]
    public let sampleMessages: [MailboxToolMessageSummary]
    public let alsoBlockSender: Bool
    public let canBlockSender: Bool
    public let requiredConfirmationPhrase: String?

    /// Total number of locally matched messages in this plan.
    public var messageCount: Int { matchedStates.count }
    /// Ordered IDs of matched messages.
    public var messageIDs: [MessageHeader.ID] { matchedStates.map(\.id) }
    /// Whether this action is reversible after confirmation.
    public var isReversible: Bool { mode.isReversible }
    /// Whether this plan requires a typed confirmation phrase before executing.
    public var requiresTypedConfirmation: Bool { mode.requiresTypedConfirmation }
}

/// Summary returned after executing a confirmed `MailboxToolCleanupPlan`.
public struct MailboxToolCleanupOutcome: Equatable, Sendable {
    public let affectedCount: Int
    public let failedCount: Int
    public let mode: MailboxToolCleanupMode
    public let blockedSenderEmail: String?
    public let undoDescription: String?
    public let warnings: [String]

    /// Creates a cleanup execution outcome summary.
    public init(
        affectedCount: Int,
        failedCount: Int = 0,
        mode: MailboxToolCleanupMode,
        blockedSenderEmail: String?,
        undoDescription: String?,
        warnings: [String] = []
    ) {
        self.affectedCount = affectedCount
        self.failedCount = failedCount
        self.mode = mode
        self.blockedSenderEmail = blockedSenderEmail
        self.undoDescription = undoDescription
        self.warnings = warnings
    }
}

/// Summary returned after marking messages read/unread or flagged/unflagged.
public struct MailboxToolMarkOutcome: Equatable, Sendable {
    public let affectedCount: Int
    public let isRead: Bool?
    public let isFlagged: Bool?
}

/// Redacted summary of one projected calendar occurrence returned by `listCalendarEvents`.
public struct MailboxToolCalendarEventSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let eventID: PIMEvent.ID
    public let sourceID: PIMSource.ID
    public let collectionID: PIMCollection.ID
    public let calendarName: String?
    public let title: String
    public let start: Date?
    public let end: Date?
    public let isAllDay: Bool
    public let location: String?
    public let attendees: [String]
    public let status: PIMEventStatus
}

/// Summary of one overlap or duplicate booking returned by `findSchedulingConflicts`.
public struct MailboxToolConflictSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: CalendarConflictKind
    public let primary: MailboxToolCalendarEventSummary
    public let secondary: MailboxToolCalendarEventSummary
    public let overlapStart: Date
    public let overlapEnd: Date
    public let isCrossCalendar: Bool
}

/// Result of conflict inspection over a bounded interval, including recurrence and source-read completeness.
public struct MailboxToolConflictAnalysisReport: Equatable, Sendable {
    /// Detected overlaps and duplicate bookings inside the inspected interval.
    public let conflicts: [MailboxToolConflictSummary]
    /// Number of busy recurring calendar series whose occurrences could not be fully projected.
    public let incompleteRecurrenceSeriesCount: Int
    /// Number of calendar sources whose collection index or cached events could not be read.
    public let unreadableCalendarSourceCount: Int
    /// `true` when every calendar source was readable and every busy recurring series projected cleanly.
    public var isComplete: Bool {
        incompleteRecurrenceSeriesCount == 0 && unreadableCalendarSourceCount == 0
    }

    /// Creates a conflict analysis report.
    public init(
        conflicts: [MailboxToolConflictSummary],
        incompleteRecurrenceSeriesCount: Int,
        unreadableCalendarSourceCount: Int = 0
    ) {
        self.conflicts = conflicts
        self.incompleteRecurrenceSeriesCount = max(0, incompleteRecurrenceSeriesCount)
        self.unreadableCalendarSourceCount = max(0, unreadableCalendarSourceCount)
    }
}

/// Redacted summary of one cached task returned by `listTasks`.
public struct MailboxToolTaskSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let sourceID: PIMSource.ID
    public let collectionID: PIMCollection.ID
    public let listName: String?
    public let title: String
    public let notes: String?
    public let due: Date?
    public let dueIsDateOnly: Bool
    public let status: PIMTaskStatus

    /// Creates a redacted task summary.
    public init(
        id: String,
        sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID,
        listName: String?,
        title: String,
        notes: String?,
        due: Date?,
        dueIsDateOnly: Bool = false,
        status: PIMTaskStatus
    ) {
        self.id = id
        self.sourceID = sourceID
        self.collectionID = collectionID
        self.listName = listName
        self.title = title
        self.notes = notes
        self.due = due
        self.dueIsDateOnly = dueIsDateOnly
        self.status = status
    }
}

/// Shared, cache-only, privacy-enforcing tool runtime used by both Brev's built-in assistant
/// and `LocalMCPBroker` (external MCP/ACP agents).
@MainActor
public final class MailboxToolRuntime {
    /// Maximum messages returned by `searchMessages`.
    public static let maxSearchResults = 50
    /// Maximum UTF-8 bytes returned for one message body.
    public static let maxReadMessageBytes = 24 * 1024
    /// Maximum messages included in one `readThread` response.
    public static let maxThreadMessages = 12
    /// Maximum combined UTF-8 bytes returned by `readThread`.
    public static let maxThreadBytes = 48 * 1024
    /// Maximum calendar query window in days.
    public static let maxCalendarRangeDays = 90
    /// Maximum messages staged in a single built-in sender cleanup plan.
    public static let maxCleanupBatchSize = 250
    /// Maximum messages mutated in a single mark-read/flag batch.
    public static let maxMarkBatchSize = 250
    /// Maximum UTF-8 bytes returned per indexed attachment excerpt in Attachment Q&A.
    public static let maxAttachmentExcerptBytes = 16384

    private let backendsProvider: @MainActor () -> [any MailBackend]
    private let calendarProvider: @Sendable () async -> MailboxToolCalendarSnapshot
    private let memoryStore: AgentMemoryStore
    private let semanticSearchIndex: LocalSemanticSearchIndex
    private let now: @Sendable () -> Date
    private let timeZone: @Sendable () -> TimeZone

    /// Creates a shared mailbox, calendar, task, cleanup, and memory tool runtime.
    public init(
        backendsProvider: @escaping @MainActor () -> [any MailBackend],
        calendarProvider: @escaping @Sendable () async -> MailboxToolCalendarSnapshot = { .empty },
        memoryStore: AgentMemoryStore = .shared,
        semanticSearchIndex: LocalSemanticSearchIndex = LocalSemanticSearchIndex(),
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: @escaping @Sendable () -> TimeZone = { .current }
    ) {
        self.backendsProvider = backendsProvider
        self.calendarProvider = calendarProvider
        self.memoryStore = memoryStore
        self.semanticSearchIndex = semanticSearchIndex
        self.now = now
        self.timeZone = timeZone
    }

    /// Current time zone configured on this runtime for calendar-day arithmetic and floating all-day projection.
    public nonisolated var currentTimeZone: TimeZone {
        timeZone()
    }

    // MARK: - Mail Read Tools

    /// Lists visible accounts allowed under `scope`.
    public func listAccounts(scope: MailboxToolCallerScope) throws -> [MailboxToolAccountSummary] {
        let backends = try authorizedBackends(for: scope)
        let includeEmail: Bool
        switch scope {
        case .builtInAssistant: includeEmail = true
        case .externalAgent: includeEmail = false
        }
        return backends.map { backend in
            let label = backend.account.displayName.isEmpty
                ? backend.account.emailAddress
                : backend.account.displayName
            return MailboxToolAccountSummary(
                id: backend.account.id,
                label: label,
                emailAddress: includeEmail ? backend.account.emailAddress : nil
            )
        }
    }

    /// Lists local folders for `accountID`.
    public func listFolders(
        accountID: String,
        scope: MailboxToolCallerScope
    ) async throws -> [MailboxToolFolderSummary] {
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let folders = try await backend.cachedFolders()
        return folders.map { folder in
            MailboxToolFolderSummary(
                id: folder.id,
                name: folder.name,
                role: folder.role,
                unreadCount: folder.unreadCount
            )
        }
    }

    /// Reports per-folder local cache coverage using `MailboxAvailabilityProviding` when available.
    public func getCacheCoverage(
        accountID: String,
        scope: MailboxToolCallerScope
    ) async throws -> MailboxToolCacheCoverage {
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let folders = try await backend.cachedFolders()
        let availability = backend.extensionService(MailboxAvailabilityProviding.self)
        let folderRows = folders
            .filter { $0.role != .trash && $0.role != .spam }
            .map { folder in
                MailboxToolCacheCoverage.FolderCoverage(
                    id: folder.id,
                    name: folder.name,
                    role: folder.role,
                    isIncomplete: availability?.hasIncompleteCache(in: folder) ?? false
                )
            }
        return MailboxToolCacheCoverage(
            accountID: accountID,
            retryAvailableAt: availability?.retryAvailableAt,
            folders: folderRows
        )
    }

    /// Searches locally cached mail with structured filters, excluding Trash/Spam and redacting sign-in codes.
    public func searchMessages(
        accountID: String,
        filter: MailboxToolSearchFilter,
        scope: MailboxToolCallerScope,
        isStillAuthorized: (@MainActor () -> Bool)? = nil
    ) async throws -> MailboxToolSearchResult {
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let indexStartGeneration = await semanticSearchIndex.accountGeneration(for: backend.account.id)
        let folders = try await backend.cachedFolders()
        let excludedFolderIDs = Set(folders.filter { $0.role == .trash || $0.role == .spam }.map(\.id))

        let trimmedFolder = filter.folderID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetFolderID = trimmedFolder?.isEmpty == false ? trimmedFolder : nil
        if let targetFolderID, excludedFolderIDs.contains(targetFolderID) {
            throw MailboxToolError.excludedFolder("Searching Trash or Spam is permanently excluded.")
        }

        let dateRange: ClosedRange<Date>?
        if let after = filter.after, let before = filter.before {
            guard after <= before else {
                throw MailboxToolError.invalidArgument("'after' date must be earlier than or equal to 'before' date.")
            }
            dateRange = after ... before
        } else if let after = filter.after {
            guard after <= Date.distantFuture else {
                throw MailboxToolError.invalidArgument("'after' date is outside the supported range.")
            }
            dateRange = after ... Date.distantFuture
        } else if let before = filter.before {
            guard before >= Date.distantPast else {
                throw MailboxToolError.invalidArgument("'before' date is outside the supported range.")
            }
            dateRange = Date.distantPast ... before
        } else {
            dateRange = nil
        }

        var query = SearchQuery(
            text: filter.query.trimmingCharacters(in: .whitespacesAndNewlines),
            folderID: targetFolderID,
            from: Self.nonEmptyTrimmed(filter.exactFromEmail) ?? Self.nonEmptyTrimmed(filter.from),
            to: Self.nonEmptyTrimmed(filter.to),
            dateRange: dateRange,
            hasAttachments: filter.hasAttachments,
            isUnread: filter.isUnread,
            isFlagged: filter.isFlagged,
            subject: Self.nonEmptyTrimmed(filter.subject),
            execution: .cacheOnly
        )

        // Thread IDs are resolved in post-filtering. Backends ignore an empty
        // query, so constrain a thread-only lookup to eligible cached folders.
        if filter.mailScope?.threadID != nil, !query.hasSearchCriteria {
            let eligible = Set(folders.map(\.id)).subtracting(excludedFolderIDs)
            query.folderIDs = filter.mailScope?.threadMembers.map { eligible.intersection($0.keys) } ?? eligible
            if query.folderIDs?.isEmpty == true { return MailboxToolSearchResult(messages: [], truncated: false) }
        }
        let excludedMessageIDs = try await Self.excludedMessageIDs(in: folders, backend: backend)
        let headers = try await backend.search(query)
        let filtered = headers.filter { header in
            !excludedFolderIDs.contains(header.folderID)
                && !excludedMessageIDs.contains(header.id)
                && Self.matchesPostFilters(header, filter: filter, dateRange: dateRange)
        }
        let limit = min(max(1, filter.limit), Self.maxSearchResults)

        var orderedHeaders = filtered
        if filter.enableSemanticRerank, LocalSemanticSearchIndex.supportsSemanticQuery(query.text) {
            orderedHeaders = await hybridRankCachedHeaders(
                accountID: accountID,
                scope: scope,
                indexStartGeneration: indexStartGeneration,
                isStillAuthorized: isStillAuthorized,
                queryText: query.text,
                lexicalMatches: filtered,
                backend: backend,
                folders: folders,
                targetFolderID: targetFolderID,
                excludedFolderIDs: excludedFolderIDs,
                excludedMessageIDs: excludedMessageIDs,
                filter: filter,
                dateRange: dateRange,
                limit: limit
            )
        }

        // Re-verify live account presence and caller authorization after all async search / ranking
        // calls so an account removed or revoked mid-flight never returns captured lexical matches.
        _ = try resolveBackend(accountID: accountID, scope: scope)
        if let isStillAuthorized, !isStillAuthorized() {
            throw MailboxToolError.scopeNotPermitted("Account authorization was revoked before search completed.")
        }

        let summaries = orderedHeaders.prefix(limit).map(Self.makeSummary(from:))
        return MailboxToolSearchResult(
            messages: summaries,
            truncated: orderedHeaders.count > limit
        )
    }

    /// Invalidates any retained in-memory semantic search vectors for `accountID`.
    public func clearSemanticIndex(accountID: String) async {
        await semanticSearchIndex.clear(accountID: accountID)
    }

    /// Reads locally indexed attachment text for a message or search query without hitting the network.
    /// Trash/Spam messages are permanently excluded, sign-in codes/links are redacted, and each
    /// excerpt is capped at `maxAttachmentExcerptBytes` UTF-8 bytes with filename attribution.
    public func readAttachmentText(
        accountID: String,
        messageID: String? = nil,
        query: String? = nil,
        folderID: Folder.ID? = nil,
        senderEmail: String? = nil,
        mailScope: AIAgentMailScope? = nil,
        limit: Int = 5,
        scope: MailboxToolCallerScope
    ) async throws -> [MailboxToolAttachmentTextExcerpt] {
        let trimmedMessageID = Self.nonEmptyTrimmed(messageID)
        let trimmedQuery = Self.nonEmptyTrimmed(query)
        let trimmedFolderID = Self.nonEmptyTrimmed(folderID)
        let normalizedSenderEmail = Self.nonEmptyTrimmed(senderEmail)?.lowercased()
        guard trimmedMessageID != nil || trimmedQuery != nil else {
            throw MailboxToolError.invalidArgument("Provide either 'message_id' or 'query' to read attachment text.")
        }

        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let folders = try await backend.cachedFolders()
        let excludedFolderIDs = Set(folders.filter { $0.role == .trash || $0.role == .spam }.map(\.id))
        if let trimmedFolderID, excludedFolderIDs.contains(trimmedFolderID) {
            throw MailboxToolError.excludedFolder("Reading attachments in Trash or Spam is permanently excluded.")
        }
        let excludedIDs = try await Self.excludedMessageIDs(in: folders, backend: backend)

        if let targetID = trimmedMessageID, excludedIDs.contains(targetID) {
            throw MailboxToolError.excludedFolder("Reading attachments in Trash or Spam is permanently excluded.")
        }

        guard let attachmentIndex = backend.extensionService(LocalAttachmentTextIndexing.self),
              attachmentIndex.isAttachmentTextReadingEnabled
        else {
            return []
        }

        let boundedLimit = min(max(1, limit), 10)
        var eligibleParentIDs = Set<MessageHeader.ID>()
        let candidateFolderIDs: [Folder.ID] = if let trimmedFolderID {
            [trimmedFolderID]
        } else {
            folders.filter { !excludedFolderIDs.contains($0.id) }.map(\.id)
        }
        for candidateFolderID in candidateFolderIDs {
            if let members = mailScope?.threadMembers, members[candidateFolderID] == nil { continue }
            let scopedHeaders = try await backend.search(SearchQuery(
                text: "",
                folderID: candidateFolderID,
                from: normalizedSenderEmail,
                execution: .cacheOnly
            ))
            guard attachmentIndex.isAttachmentTextReadingEnabled else {
                return []
            }
            for header in scopedHeaders {
                if let trimmedFolderID, header.folderID != trimmedFolderID { continue }
                if mailScope?.matches(header) == false { continue }
                guard !excludedFolderIDs.contains(header.folderID),
                      !excludedIDs.contains(header.id)
                else { continue }
                if let normalizedSenderEmail,
                   header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != normalizedSenderEmail {
                    continue
                }
                eligibleParentIDs.insert(header.id)
            }
        }

        let rawRows: [LocalIndexedAttachmentText]
        if let targetID = trimmedMessageID {
            if trimmedFolderID != nil || normalizedSenderEmail != nil || mailScope?.isNarrow == true,
               !eligibleParentIDs.contains(targetID) {
                throw MailboxToolError.scopeNotPermitted("Requested attachment is outside the active chat scope.")
            }
            let rows = await attachmentIndex.indexedAttachmentTexts(for: targetID)
            guard attachmentIndex.isAttachmentTextReadingEnabled else {
                return []
            }
            if rows.contains(where: { excludedFolderIDs.contains($0.folderID) }) {
                throw MailboxToolError.excludedFolder("Reading attachments in Trash or Spam is permanently excluded.")
            }
            // Never expose orphaned attachment rows whose canonical parent message was deleted.
            guard eligibleParentIDs.contains(targetID) else {
                return []
            }
            if let filterQuery = trimmedQuery?.lowercased() {
                rawRows = rows.filter {
                    $0.filename.lowercased().contains(filterQuery) || $0.text.lowercased().contains(filterQuery)
                }
            } else {
                rawRows = rows
            }
        } else if let searchQuery = trimmedQuery {
            let indexedIDs = await attachmentIndex.indexedAttachmentMessageIDs()
            guard attachmentIndex.isAttachmentTextReadingEnabled else {
                return []
            }
            let eligibleIndexedParentIDs = eligibleParentIDs.intersection(indexedIDs)
            if eligibleIndexedParentIDs.isEmpty {
                return []
            }
            rawRows = await attachmentIndex.searchIndexedAttachments(
                query: searchQuery,
                excludedFolderIDs: excludedFolderIDs,
                excludedMessageIDs: excludedIDs,
                allowedFolderID: nil,
                allowedMessageIDs: eligibleIndexedParentIDs,
                limit: boundedLimit
            )
            guard attachmentIndex.isAttachmentTextReadingEnabled else {
                return []
            }
        } else {
            rawRows = []
        }

        return rawRows
            .filter {
                eligibleParentIDs.contains($0.messageID)
                    && !excludedFolderIDs.contains($0.folderID)
                    && !excludedIDs.contains($0.messageID)
            }
            .prefix(boundedLimit)
            .map { row in
                let redacted = Self.redactSignInCodes(row.text)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let (bounded, truncated) = Self.truncateUTF8(redacted, maxBytes: Self.maxAttachmentExcerptBytes)
                return MailboxToolAttachmentTextExcerpt(
                    messageID: row.messageID,
                    attachmentID: row.attachmentID,
                    filename: row.filename,
                    excerpt: bounded,
                    truncated: truncated
                )
            }
    }

    /// Returns `true` only when `accountID` is accessible in `scope` and its live
    /// `LocalAttachmentTextIndexing` capability currently permits reading indexed attachment text.
    public func isAttachmentTextReadingEnabled(
        accountID: String,
        scope: MailboxToolCallerScope
    ) -> Bool {
        guard let backend = try? resolveBackend(accountID: accountID, scope: scope),
              let attachmentIndex = backend.extensionService(LocalAttachmentTextIndexing.self)
        else {
            return false
        }
        return attachmentIndex.isAttachmentTextReadingEnabled
    }

    private func hybridRankCachedHeaders(
        accountID: String,
        scope: MailboxToolCallerScope,
        indexStartGeneration: LocalSemanticSearchIndex.AccountGeneration,
        isStillAuthorized: (@MainActor () -> Bool)?,
        queryText: String,
        lexicalMatches: [MessageHeader],
        backend: any MailBackend,
        folders: [Folder],
        targetFolderID: Folder.ID?,
        excludedFolderIDs: Set<Folder.ID>,
        excludedMessageIDs: Set<MessageHeader.ID>,
        filter: MailboxToolSearchFilter,
        dateRange: ClosedRange<Date>?,
        limit: Int
    ) async -> [MessageHeader] {
        var headersByID: [MessageHeader.ID: MessageHeader] = [:]
        for header in lexicalMatches {
            headersByID[header.id] = header
        }

        // Gather a bounded cache-only pool of eligible cached headers so conceptual queries
        // can recall relevant messages even when exact words differ from FTS tokens.
        let candidateFolders: [Folder]
        if let targetFolderID {
            candidateFolders = folders.filter { $0.id == targetFolderID && !excludedFolderIDs.contains($0.id) }
        } else {
            candidateFolders = folders.filter { !excludedFolderIDs.contains($0.id) }
        }

        var extraCandidates: [MessageHeader] = []
        extraCandidates.reserveCapacity(128)
        for folder in candidateFolders {
            if let members = filter.mailScope?.threadMembers, members[folder.id] == nil { continue }
            guard extraCandidates.count < 250 else { break }
            let cachedPage = await (try? backend.search(SearchQuery(
                text: "",
                folderID: folder.id,
                execution: .cacheOnly
            ))) ?? []
            for header in cachedPage {
                guard !excludedFolderIDs.contains(header.folderID),
                      !excludedMessageIDs.contains(header.id),
                      Self.matchesPostFilters(header, filter: filter, dateRange: dateRange),
                      headersByID[header.id] == nil
                else { continue }
                headersByID[header.id] = header
                extraCandidates.append(header)
                if extraCandidates.count >= 250 { break }
            }
        }

        guard !headersByID.isEmpty else { return lexicalMatches }

        // Re-verify live account presence, caller consent, and clear-generation lifecycle BEFORE
        // writing to `semanticSearchIndex` so a search suspended across account removal or consent
        // revocation can never repopulate cleared semantic vectors.
        guard !Task.isCancelled,
              (try? resolveBackend(accountID: accountID, scope: scope)) != nil,
              isStillAuthorized?() ?? true
        else {
            return lexicalMatches
        }

        let documents: [LocalSemanticSearchDocument] = headersByID.values.map { header in
            let safeSnippet = Self.redactSignInCodes(header.snippet)
            let safeSubject = Self.redactSignInCodes(header.subject)
            let sender = [header.from.name, header.from.email].compactMap { $0 }.joined(separator: " ")
            return LocalSemanticSearchDocument(
                id: header.id,
                accountID: backend.account.id,
                folderID: header.folderID,
                text: "\(safeSubject) \(sender) \(safeSnippet)"
            )
        }
        let indexed = await semanticSearchIndex.upsert(
            documents,
            forAccountID: backend.account.id,
            expectedGeneration: indexStartGeneration
        )
        guard indexed else { return lexicalMatches }

        let semanticMinimumScore = lexicalMatches.isEmpty ? 0.22 : 0.32
        let semanticHits = await semanticSearchIndex.search(
            query: queryText,
            accountID: backend.account.id,
            excludedFolderIDs: excludedFolderIDs,
            allowedIDs: Set(headersByID.keys),
            limit: max(limit * 2, 20),
            minimumScore: semanticMinimumScore
        )

        guard !semanticHits.isEmpty else { return lexicalMatches }

        let fusedIDs = LocalHybridSearchRanker.reciprocalRankFusion(
            lexicalIDs: lexicalMatches.map(\.id),
            semanticHits: semanticHits,
            limit: max(limit + 1, lexicalMatches.count + semanticHits.count)
        )
        return fusedIDs.compactMap { headersByID[$0] }
    }

    /// Resolves cached, non-Trash/non-Spam message summaries for `messageIDs` (cache-only, zero network).
    public func cachedHeaderSummaries(
        accountID: String,
        messageIDs: Set<String>,
        scope: MailboxToolCallerScope
    ) async throws -> [String: MailboxToolMessageSummary] {
        guard !messageIDs.isEmpty else { return [:] }
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let folders = try await backend.cachedFolders()
        let excludedFolderIDs = Set(folders.filter { $0.role == .trash || $0.role == .spam }.map(\.id))
        let excludedIDs = try await Self.excludedMessageIDs(in: folders, backend: backend)
        let found = try await Self.findHeaders(
            messageIDs: messageIDs,
            in: backend,
            folders: folders,
            excludedFolderIDs: excludedFolderIDs,
            excludedMessageIDs: excludedIDs
        )
        return found.mapValues(Self.makeSummary(from:))
    }

    /// Resolves the canonical `MailSourceID` for `accountID` under `scope` without hitting the network.
    public func resolvedSourceID(
        accountID: String,
        scope: MailboxToolCallerScope
    ) async -> MailSourceID? {
        guard let backend = try? resolveBackend(accountID: accountID, scope: scope) else {
            return nil
        }
        if let mailbox = try? await backend.currentMailbox() {
            return backend.sourceID(for: mailbox)
        }
        return MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
    }

    /// Reads one cached message body as sanitized, OTP-redacted plain text without hitting the network.
    public func readMessage(
        accountID: String,
        messageID: String,
        scope: MailboxToolCallerScope
    ) async throws -> MailboxToolMessageDetail {
        let trimmedID = messageID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw MailboxToolError.invalidArgument("Missing required 'message_id'.")
        }
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let folders = try await backend.cachedFolders()
        let excludedFolderIDs = Set(folders.filter { $0.role == .trash || $0.role == .spam }.map(\.id))
        let excludedIDs = try await Self.excludedMessageIDs(in: folders, backend: backend)
        if excludedIDs.contains(trimmedID) {
            throw MailboxToolError.excludedFolder("Reading messages in Trash or Spam is permanently excluded.")
        }

        let headers = try await Self.findHeaders(
            messageIDs: [trimmedID],
            in: backend,
            folders: folders,
            excludedFolderIDs: excludedFolderIDs,
            excludedMessageIDs: excludedIDs
        )
        guard let header = headers[trimmedID] else {
            throw MailboxToolError.messageNotFound
        }
        guard let cacheProvider = backend.extensionService(CachedMessageBodyProviding.self),
              let body = await cacheProvider.cachedBody(for: trimmedID, sourceID: nil)
        else {
            throw MailboxToolError.bodyNotCached
        }
        return Self.makeMessageDetail(header: header, body: body, maxBytes: Self.maxReadMessageBytes)
    }

    /// Reads the chronological cached conversation around `messageID`, strictly cache-only and Trash/Spam-excluded.
    public func readThread(
        accountID: String,
        messageID: String,
        scope: MailboxToolCallerScope
    ) async throws -> MailboxToolThreadDetail {
        let trimmedID = messageID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw MailboxToolError.invalidArgument("Missing required 'message_id'.")
        }
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let folders = try await backend.cachedFolders()
        let excludedFolderIDs = Set(folders.filter { $0.role == .trash || $0.role == .spam }.map(\.id))
        let excludedIDs = try await Self.excludedMessageIDs(in: folders, backend: backend)
        if excludedIDs.contains(trimmedID) {
            throw MailboxToolError.excludedFolder("Reading messages in Trash or Spam is permanently excluded.")
        }

        let anchorMap = try await Self.findHeaders(
            messageIDs: [trimmedID],
            in: backend,
            folders: folders,
            excludedFolderIDs: excludedFolderIDs,
            excludedMessageIDs: excludedIDs
        )
        guard let anchor = anchorMap[trimmedID] else {
            throw MailboxToolError.messageNotFound
        }

        var threadHeaders: [MessageHeader] = []
        if let conversationProvider = backend.extensionService(CachedConversationProviding.self),
           let mailbox = try? await backend.currentMailbox() {
            let sourceID = backend.sourceID(for: mailbox)
            let member = ConversationMember(sourceID: sourceID, header: anchor)
            if let snapshot = try? await conversationProvider.cachedConversation(
                around: member,
                includeSpamAndTrash: false
            ) {
                threadHeaders = snapshot.members.map(\.header).filter {
                    !excludedFolderIDs.contains($0.folderID) && !excludedIDs.contains($0.id)
                }
            }
        }

        if threadHeaders.isEmpty {
            for folder in folders where folder.role != .trash && folder.role != .spam {
                let matches = try await backend.search(SearchQuery(
                    text: "",
                    folderID: folder.id,
                    execution: .cacheOnly
                ))
                for header in matches where !excludedFolderIDs.contains(header.folderID)
                    && !excludedIDs.contains(header.id)
                    && (header.id == anchor.id || (!anchor.threadID.isEmpty && header.threadID == anchor.threadID)) {
                    threadHeaders.append(header)
                }
            }
        }

        if !threadHeaders.contains(where: { $0.id == anchor.id }) {
            threadHeaders.append(anchor)
        }

        // Deduplicate by message ID and sort oldest -> newest for chronological reading.
        var seen = Set<MessageHeader.ID>()
        let uniqueSorted = threadHeaders
            .sorted { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date < rhs.date }
                return lhs.id < rhs.id
            }
            .filter { seen.insert($0.id).inserted }

        let totalCount = uniqueSorted.count
        let window = Array(uniqueSorted.suffix(Self.maxThreadMessages))
        let cacheProvider = backend.extensionService(CachedMessageBodyProviding.self)

        var details: [MailboxToolMessageDetail] = []
        var usedBytes = 0
        for header in window {
            let remaining = max(Self.maxThreadBytes - usedBytes, 0)
            guard remaining > 0 else { break }
            let perMessageCap = min(Self.maxReadMessageBytes, remaining)

            if let body = await cacheProvider?.cachedBody(for: header.id, sourceID: nil) {
                let detail = Self.makeMessageDetail(header: header, body: body, maxBytes: perMessageCap)
                usedBytes += detail.bodyText.utf8.count
                details.append(detail)
            } else {
                let safeSnippet = Self.redactSignInCodes(header.snippet)
                let (bounded, truncated) = Self.truncateUTF8(safeSnippet, maxBytes: perMessageCap)
                usedBytes += bounded.utf8.count
                details.append(
                    MailboxToolMessageDetail(
                        id: header.id,
                        threadID: header.threadID,
                        folderID: header.folderID,
                        from: Self.formatCorrespondent(header.from),
                        to: header.to.map(Self.formatCorrespondent),
                        cc: header.cc.map(Self.formatCorrespondent),
                        subject: Self.redactSignInCodes(header.subject),
                        date: header.date,
                        bodyText: bounded,
                        isBodyTruncated: truncated,
                        attachments: []
                    )
                )
            }
        }

        return MailboxToolThreadDetail(
            accountID: accountID,
            anchorMessageID: anchor.id,
            messages: details,
            omittedMessageCount: max(0, totalCount - details.count)
        )
    }

    /// Searches local cached contacts for `accountID` without making network calls or prompting OS Contacts.
    public func lookupContact(
        accountID: String,
        query: String,
        limit: Int = 8,
        scope: MailboxToolCallerScope
    ) async throws -> [MailboxToolContactSummary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MailboxToolError.invalidArgument("Missing required contact search query.")
        }
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        guard let contactLookup = backend.extensionService(ContactLookupProviding.self),
              let mailbox = try? await backend.currentMailbox()
        else { return [] }

        let sourceID = backend.sourceID(for: mailbox)
        let boundedLimit = min(max(1, limit), 25)
        let results = try await contactLookup.contacts(
            matching: ContactLookupQuery(text: trimmed, sourceID: sourceID, limit: boundedLimit)
        )
        return results.map { match in
            MailboxToolContactSummary(
                id: match.id,
                displayName: match.displayName,
                email: match.email,
                sourceLabel: match.sourceLabel
            )
        }
    }

    // MARK: - Built-In Inbox Cleanup & Unsubscribe Tools (Excluded from External MCP/ACP)

    /// Finds cached messages from a specific sender email or domain for built-in inbox cleanup planning.
    public func findSenderMessages(
        accountID: String,
        senderEmail: String? = nil,
        senderDomain: String? = nil,
        folderID: String? = nil,
        olderThanDays: Int? = nil,
        scope: MailboxToolCallerScope
    ) async throws -> MailboxToolSenderCleanupPreview {
        try requireBuiltInScope(scope, toolName: "find_sender_messages")
        let normalizedEmail = Self.normalizedEmail(senderEmail)
        let normalizedDomain = Self.normalizedDomain(senderDomain)
        guard normalizedEmail != nil || normalizedDomain != nil else {
            throw MailboxToolError.invalidArgument("Provide a sender email address or domain.")
        }

        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let folders = try await backend.folders()
        let matched = try await Self.matchedSenderHeaders(
            in: backend,
            folders: folders,
            senderEmail: normalizedEmail,
            senderDomain: normalizedDomain,
            folderID: folderID,
            olderThanDays: olderThanDays,
            now: now()
        )

        let folderNamesByID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.name) })
        var folderCounts: [String: Int] = [:]
        for header in matched {
            let name = folderNamesByID[header.folderID] ?? header.folderID
            folderCounts[name, default: 0] += 1
        }

        var unsubscribeOptions: ListUnsubscribeOptions?
        if let first = matched.first,
           let provider = backend.extensionService(CachedListUnsubscribeProviding.self),
           let mailbox = try? await backend.currentMailbox() {
            unsubscribeOptions = await provider.cachedListUnsubscribe(
                for: first.id,
                sourceID: backend.sourceID(for: mailbox)
            )
        }

        return MailboxToolSenderCleanupPreview(
            accountID: accountID,
            matchedSenderEmail: normalizedEmail,
            matchedSenderDomain: normalizedDomain,
            totalCount: matched.count,
            messageIDs: matched.map(\.id),
            folderCounts: folderCounts,
            sampleMessages: matched.prefix(5).map(Self.makeSummary(from:)),
            canBlockSender: backend.capabilities.contains(.blockSender),
            hasSpamFolder: folders.contains { $0.role == .spam },
            hasTrashFolder: folders.contains { $0.role == .trash },
            unsubscribeOptions: unsubscribeOptions
        )
    }

    /// Builds a reviewed inbox cleanup plan (Spam + optional Block, Trash, Archive, or Permanent Delete).
    /// Strictly restricted to Brev's built-in assistant; never exposed to external MCP/ACP agents.
    public func planCleanup(
        accountID: String,
        senderEmail: String? = nil,
        senderDomain: String? = nil,
        folderID: String? = nil,
        olderThanDays: Int? = nil,
        mode: MailboxToolCleanupMode,
        alsoBlockSender: Bool = false,
        scope: MailboxToolCallerScope
    ) async throws -> MailboxToolCleanupPlan {
        try requireBuiltInScope(scope, toolName: "plan_cleanup")
        let normalizedEmail = Self.normalizedEmail(senderEmail)
        let normalizedDomain = Self.normalizedDomain(senderDomain)
        guard normalizedEmail != nil || normalizedDomain != nil else {
            throw MailboxToolError.invalidArgument("Provide a sender email address or domain to clean up.")
        }

        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let folders = try await backend.folders()
        let targetFolder: Folder?
        switch mode {
        case .moveToSpam:
            guard let spam = folders.first(where: { $0.role == .spam }) else {
                throw MailboxToolError.folderNotFound("Spam")
            }
            targetFolder = spam
        case .moveToTrash:
            guard let trash = folders.first(where: { $0.role == .trash }) else {
                throw MailboxToolError.folderNotFound("Trash")
            }
            targetFolder = trash
        case .archive:
            guard let archive = NotificationActionExecutor.archiveDestinationFolder(in: folders) else {
                throw MailboxToolError.folderNotFound("Archive")
            }
            targetFolder = archive
        case .deletePermanently:
            guard let trash = folders.first(where: { $0.role == .trash }) else {
                throw MailboxToolError.folderNotFound("Trash")
            }
            if let folderID, folderID != trash.id {
                throw MailboxToolError.invalidArgument(
                    "Permanent deletion is only guaranteed for messages already in Trash. Move messages to Trash first."
                )
            }
            targetFolder = trash
        }

        let effectiveFolderID = mode == .deletePermanently ? targetFolder?.id : folderID
        let matched = try await Array(
            Self.matchedSenderHeaders(
                in: backend,
                folders: folders,
                senderEmail: normalizedEmail,
                senderDomain: normalizedDomain,
                folderID: effectiveFolderID,
                olderThanDays: olderThanDays,
                allowTrashFolderOnly: mode == .deletePermanently,
                now: now()
            ).prefix(Self.maxCleanupBatchSize)
        )

        let folderNamesByID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.name) })
        var folderCounts: [String: Int] = [:]
        for header in matched {
            let name = folderNamesByID[header.folderID] ?? header.folderID
            folderCounts[name, default: 0] += 1
        }

        let canBlock = normalizedEmail != nil && backend.capabilities.contains(.blockSender)
        let phrase = mode.requiresTypedConfirmation && !matched.isEmpty ? "DELETE \(matched.count)" : nil

        return MailboxToolCleanupPlan(
            id: UUID(),
            accountID: accountID,
            mode: mode,
            senderEmail: normalizedEmail,
            senderDomain: normalizedDomain,
            targetFolder: targetFolder,
            matchedStates: matched.map(MailboxToolMatchedMessageState.init(header:)),
            folderCounts: folderCounts,
            sampleMessages: matched.prefix(5).map(Self.makeSummary(from:)),
            alsoBlockSender: alsoBlockSender && canBlock,
            canBlockSender: canBlock,
            requiredConfirmationPhrase: phrase
        )
    }

    /// Executes a user-confirmed `MailboxToolCleanupPlan` with undo registration for reversible moves.
    public func executeCleanup(
        _ plan: MailboxToolCleanupPlan,
        confirmationPhrase: String? = nil,
        alsoBlockSender: Bool? = nil,
        undoQueue: UndoQueue? = nil,
        scope: MailboxToolCallerScope
    ) async throws -> MailboxToolCleanupOutcome {
        try requireBuiltInScope(scope, toolName: "execute_cleanup")
        if let requiredPhrase = plan.requiredConfirmationPhrase {
            let trimmed = confirmationPhrase?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard trimmed == requiredPhrase else {
                throw MailboxToolError.confirmationRequired(expectedPhrase: requiredPhrase)
            }
        }

        let backend = try resolveBackend(accountID: plan.accountID, scope: scope)
        let folders = try await backend.folders()
        let ids = plan.messageIDs

        var affectedCount = 0
        var failedCount = 0
        var warnings: [String] = []
        var undoDescription: String?
        if !ids.isEmpty {
            switch plan.mode {
            case .moveToSpam, .moveToTrash, .archive:
                guard let destination = plan.targetFolder else {
                    throw MailboxToolError.folderNotFound(plan.mode.rawValue)
                }
                let bySourceFolder = Dictionary(grouping: plan.matchedStates, by: \.folderID)
                let movableFolderIDs = bySourceFolder.keys.sorted().filter { $0 != destination.id }
                let sourceID: MailSourceID? = await (try? backend.currentMailbox()).map { backend.sourceID(for: $0) }
                let label: String
                switch plan.mode {
                case .moveToSpam: label = String(localized: "Moved to Spam", bundle: .module)
                case .moveToTrash: label = String(localized: "Moved to Trash", bundle: .module)
                case .archive: label = String(localized: "Archived", bundle: .module)
                case .deletePermanently: label = ""
                }

                if let undoQueue, let sourceID {
                    var receipts: [MailMoveUndo] = []
                    var missingUndoCount = 0
                    let lease = undoQueue.beginMutation()
                    defer {
                        // Register completed move receipts only when every moved batch produced a valid receipt;
                        // `UndoQueue.registerMoves` discards mixed batches containing `nil`.
                        if !receipts.isEmpty, missingUndoCount == 0 {
                            undoQueue.registerMoves(receipts.map(Optional.some), description: label, lease: lease)
                        }
                        undoQueue.endMutation(lease)
                    }
                    var firstFailure: Error?
                    for folderID in movableFolderIDs {
                        let batch = bySourceFolder[folderID, default: []].map(\.id)
                        guard !batch.isEmpty else { continue }
                        let sourceFolder = folders.first { $0.id == folderID }
                            ?? Folder(id: folderID, name: folderID, role: .custom)
                        do {
                            let receipt = try await backend.moveWithUndo(
                                messageIDs: batch,
                                from: sourceFolder,
                                to: destination,
                                sourceID: sourceID
                            )
                            if let receipt {
                                receipts.append(receipt)
                            } else {
                                missingUndoCount += batch.count
                            }
                            affectedCount += batch.count
                        } catch {
                            // The server can have moved some of them before it stopped. Those have no Undo.
                            let moved = Self.completedCount(in: error)
                            affectedCount += moved
                            missingUndoCount += moved
                            failedCount += batch.count - moved
                            if firstFailure == nil {
                                firstFailure = error
                            }
                            warnings.append(
                                String(
                                    localized: "\(batch.count - moved) messages in “\(sourceFolder.name)” couldn't be moved.",
                                    bundle: .module
                                ).explained(by: error)
                            )
                        }
                    }
                    if affectedCount == 0, let firstFailure {
                        throw firstFailure
                    }
                    if !receipts.isEmpty, missingUndoCount == 0 {
                        undoDescription = label
                    } else if missingUndoCount > 0 {
                        warnings.append(
                            String(localized: "\(missingUndoCount) moved messages can't be undone.", bundle: .module)
                        )
                    }
                } else {
                    var firstFailure: Error?
                    for folderID in movableFolderIDs {
                        let batch = bySourceFolder[folderID, default: []].map(\.id)
                        guard !batch.isEmpty else { continue }
                        let sourceFolder = folders.first { $0.id == folderID }
                            ?? Folder(id: folderID, name: folderID, role: .custom)
                        do {
                            try await backend.move(messageIDs: batch, to: destination)
                            affectedCount += batch.count
                        } catch {
                            let moved = Self.completedCount(in: error)
                            affectedCount += moved
                            failedCount += batch.count - moved
                            if firstFailure == nil {
                                firstFailure = error
                            }
                            warnings.append(
                                String(
                                    localized: "\(batch.count - moved) messages in “\(sourceFolder.name)” couldn't be moved.",
                                    bundle: .module
                                ).explained(by: error)
                            )
                        }
                    }
                    if affectedCount == 0, let firstFailure {
                        throw firstFailure
                    }
                }

            case .deletePermanently:
                guard let trashFolder = folders.first(where: { $0.role == .trash }) else {
                    throw MailboxToolError.folderNotFound("Trash")
                }
                guard plan.matchedStates.allSatisfy({ $0.folderID == trashFolder.id }) else {
                    throw MailboxToolError.invalidArgument(
                        "Permanent deletion is only guaranteed for messages already in Trash. Move messages to Trash first."
                    )
                }
                // Revalidate current cached Trash membership immediately before deletion so a message
                // restored out of Trash after planning is never silently trashed by `backend.delete`.
                let liveTrashHeaders = try await backend.search(SearchQuery(
                    text: "",
                    folderID: trashFolder.id,
                    execution: .cacheOnly
                ))
                let liveTrashIDs = Set(liveTrashHeaders.map(\.id))
                guard ids.allSatisfy({ liveTrashIDs.contains($0) }) else {
                    throw MailboxToolError.invalidArgument(
                        "One or more planned messages are no longer in Trash. Preview a fresh deletion plan before confirming."
                    )
                }
                do {
                    try await backend.delete(messageIDs: ids)
                    affectedCount = ids.count
                } catch let error as PartialMutationError where !error.completedMessageIDs.isEmpty {
                    affectedCount = error.completedMessageIDs.count
                    failedCount = ids.count - affectedCount
                    warnings.append(
                        String(localized: "\(failedCount) messages couldn't be deleted.", bundle: .module).explained(by: error)
                    )
                }
            }
        }

        let shouldBlock = (alsoBlockSender ?? plan.alsoBlockSender) && plan.canBlockSender
        var blockedEmail: String?
        if shouldBlock, let email = plan.senderEmail {
            do {
                try await backend.blockSender(email: email)
                blockedEmail = email
            } catch {
                if affectedCount > 0 {
                    warnings.append(
                        String(localized: "The messages are cleaned up, but \(email) couldn't be blocked.", bundle: .module)
                            .explained(by: error)
                    )
                } else {
                    throw error
                }
            }
        }

        return MailboxToolCleanupOutcome(
            affectedCount: affectedCount,
            failedCount: failedCount,
            mode: plan.mode,
            blockedSenderEmail: blockedEmail,
            undoDescription: undoDescription,
            warnings: warnings
        )
    }

    /// How many messages the server had changed when it stopped.
    private static func completedCount(in error: any Error) -> Int {
        (error as? PartialMutationError)?.completedMessageIDs.count ?? 0
    }

    /// Marks messages read/unread and/or flagged/unflagged after explicit confirmation.
    public func executeMarkMessages(
        accountID: String,
        messageIDs: [MessageHeader.ID],
        isRead: Bool? = nil,
        isFlagged: Bool? = nil,
        scope: MailboxToolCallerScope
    ) async throws -> MailboxToolMarkOutcome {
        try requireBuiltInScope(scope, toolName: "mark_messages")
        guard isRead != nil || isFlagged != nil else {
            throw MailboxToolError.invalidArgument("Specify 'is_read' or 'is_flagged'.")
        }
        let uniqueIDs = Array(NSOrderedSet(array: messageIDs.filter { !$0.isEmpty })) as? [String] ?? []
        guard !uniqueIDs.isEmpty else {
            throw MailboxToolError.invalidArgument("Provide at least one message ID.")
        }
        guard uniqueIDs.count <= Self.maxMarkBatchSize else {
            throw MailboxToolError.invalidArgument("Batch size exceeds maximum of \(Self.maxMarkBatchSize) messages.")
        }

        let backend = try resolveBackend(accountID: accountID, scope: scope)
        if let isRead {
            try await backend.setRead(isRead, for: uniqueIDs)
        }
        if let isFlagged {
            try await backend.setFlagged(isFlagged, for: uniqueIDs)
        }
        return MailboxToolMarkOutcome(
            affectedCount: uniqueIDs.count,
            isRead: isRead,
            isFlagged: isFlagged
        )
    }

    /// Reads cached `List-Unsubscribe` options for `messageID` without performing any network request.
    public func proposeUnsubscribe(
        accountID: String,
        messageID: MessageHeader.ID,
        scope: MailboxToolCallerScope
    ) async throws -> ListUnsubscribeOptions? {
        try requireBuiltInScope(scope, toolName: "propose_unsubscribe")
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        guard let provider = backend.extensionService(CachedListUnsubscribeProviding.self),
              let mailbox = try? await backend.currentMailbox()
        else { return nil }
        return await provider.cachedListUnsubscribe(
            for: messageID,
            sourceID: backend.sourceID(for: mailbox)
        )
    }

    // MARK: - Calendar & Tasks Read Tools

    /// Maps a half-open timed interval in `timeZone` onto the half-open floating UTC date interval
    /// matching the same local Gregorian calendar dates (matching `ProactiveAssistantEngine`).
    public nonisolated static func floatingAllDayUTCInterval(
        for interval: DateInterval,
        in timeZone: TimeZone
    ) -> DateInterval {
        var localGregorian = Calendar(identifier: .gregorian)
        localGregorian.timeZone = timeZone
        var utcGregorian = Calendar(identifier: .gregorian)
        utcGregorian.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt

        let firstDayComponents = localGregorian.dateComponents([.year, .month, .day], from: interval.start)
        let lastIncludedInstant = interval.end > interval.start
            ? max(interval.start, interval.end.addingTimeInterval(-0.001))
            : interval.start
        let lastDayComponents = localGregorian.dateComponents([.year, .month, .day], from: lastIncludedInstant)

        let utcStart = utcGregorian.date(from: firstDayComponents) ?? interval.start
        let utcLastDayStart = utcGregorian.date(from: lastDayComponents) ?? utcStart
        let utcEnd = utcGregorian.date(byAdding: .day, value: 1, to: utcLastDayStart)
            ?? utcLastDayStart.addingTimeInterval(86400)
        return DateInterval(start: utcStart, end: max(utcStart, utcEnd))
    }

    /// Projects non-cancelled timed occurrences against `interval` and non-cancelled floating
    /// all-day occurrences against the local-date-aligned UTC interval in `timeZone`.
    /// Cancelled recurrence exceptions remain in the input so `PIMOccurrenceProjector` suppresses
    /// overridden slots before cancelled standalone/master occurrences are dropped.
    public nonisolated static func projectActiveOccurrences(
        from events: [PIMEvent],
        in interval: DateInterval,
        timeZone: TimeZone
    ) -> [PIMEventOccurrence] {
        var localGregorian = Calendar(identifier: .gregorian)
        localGregorian.timeZone = timeZone
        var utcGregorian = Calendar(identifier: .gregorian)
        utcGregorian.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt

        let floatingInterval = floatingAllDayUTCInterval(for: interval, in: timeZone)
        let timedOccurrences = PIMOccurrenceProjector.project(events, in: interval)
            .occurrences
            .filter { !$0.event.isAllDay && $0.event.status != .cancelled }
        let allDayOccurrences = PIMOccurrenceProjector.project(events, in: floatingInterval)
            .occurrences
            .filter { occurrence in
                guard occurrence.event.isAllDay, occurrence.event.status != .cancelled else {
                    return false
                }
                guard let start = occurrence.start else { return true }
                let effectiveEnd: Date
                if let end = occurrence.end, end > start {
                    effectiveEnd = end
                } else {
                    effectiveEnd = utcGregorian.date(byAdding: .day, value: 1, to: start)
                        ?? start.addingTimeInterval(86400)
                }
                return start < floatingInterval.end && effectiveEnd > floatingInterval.start
            }

        func sortDate(for occurrence: PIMEventOccurrence) -> Date {
            guard let start = occurrence.start else { return .distantFuture }
            if occurrence.event.isAllDay {
                let dayComponents = utcGregorian.dateComponents([.year, .month, .day], from: start)
                return localGregorian.date(from: dayComponents) ?? start
            }
            return start
        }

        return (allDayOccurrences + timedOccurrences).sorted { lhs, rhs in
            let leftDate = sortDate(for: lhs)
            let rightDate = sortDate(for: rhs)
            if leftDate != rightDate { return leftDate < rightDate }
            if lhs.event.isAllDay != rhs.event.isAllDay {
                return lhs.event.isAllDay && !rhs.event.isAllDay
            }
            return lhs.id < rhs.id
        }
    }

    /// Lists projected cached calendar events inside `[start, end)` (capped at 90 days, zero network).
    public func listCalendarEvents(
        start: Date,
        end: Date,
        collectionIDs: Set<PIMCollection.ID>? = nil,
        scope: MailboxToolCallerScope
    ) async throws -> [MailboxToolCalendarEventSummary] {
        try requireCalendarReadPermission(scope)
        let interval = try validatedCalendarInterval(start: start, end: end)
        let snapshot = await calendarProvider()
        let scopedEvents = snapshot.events.filter { event in
            if let collectionIDs, !collectionIDs.isEmpty, !collectionIDs.contains(event.collectionID) {
                return false
            }
            return true
        }
        let activeOccurrences = Self.projectActiveOccurrences(
            from: scopedEvents,
            in: interval,
            timeZone: timeZone()
        )
        return activeOccurrences.map { occurrence in
            Self.makeCalendarSummary(from: occurrence, names: snapshot.calendarNamesByCollectionID)
        }
    }

    /// Counts busy incomplete recurring series in `report` that could affect conflict detection
    /// inside `interval` (excluding all-day, cancelled, post-window, and user-declined series).
    public nonisolated static func blockingIncompleteRecurrenceSeriesCount(
        in report: CalendarConflictReport,
        interval: DateInterval,
        userEmails: Set<String>
    ) -> Int {
        let normalizedUsers = Set(
            userEmails
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        return report.incompleteSeries.filter { series in
            let event = series.event
            guard !event.isAllDay, event.status != .cancelled else { return false }
            if let eventStart = event.start, eventStart >= interval.end {
                return false
            }
            if !normalizedUsers.isEmpty {
                let declinedByUser = event.attendees.contains { attendee in
                    attendee.rsvp == .declined
                        && normalizedUsers.contains(
                            attendee.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        )
                }
                if declinedByUser { return false }
            }
            return true
        }.count
    }

    /// Finds overlapping meetings and duplicate bookings inside `[start, end)` together with
    /// recurrence-coverage completeness so callers never report false certainty when busy
    /// recurring series cannot be projected.
    public func analyzeSchedulingConflicts(
        start: Date,
        end: Date,
        scope: MailboxToolCallerScope
    ) async throws -> MailboxToolConflictAnalysisReport {
        try requireCalendarReadPermission(scope)
        let interval = try validatedCalendarInterval(start: start, end: end)
        let snapshot = await calendarProvider()
        let report = CalendarConflictAnalyzer.analyze(
            events: snapshot.events,
            in: interval,
            userEmails: snapshot.userEmails
        )
        let conflicts = report.allConflicts.map { conflict in
            let primary = Self.makeCalendarSummary(from: conflict.primary, names: snapshot.calendarNamesByCollectionID)
            let secondary = Self.makeCalendarSummary(from: conflict.secondary, names: snapshot.calendarNamesByCollectionID)
            let sortedIDs = [primary.id, secondary.id].sorted()
            return MailboxToolConflictSummary(
                id: "\(conflict.kind.rawValue)|\(sortedIDs[0])|\(sortedIDs[1])",
                kind: conflict.kind,
                primary: primary,
                secondary: secondary,
                overlapStart: conflict.overlapInterval.start,
                overlapEnd: conflict.overlapInterval.end,
                isCrossCalendar: conflict.isCrossCalendar
            )
        }
        let blockingIncompleteCount = Self.blockingIncompleteRecurrenceSeriesCount(
            in: report,
            interval: interval,
            userEmails: snapshot.userEmails
        )
        return MailboxToolConflictAnalysisReport(
            conflicts: conflicts,
            incompleteRecurrenceSeriesCount: blockingIncompleteCount,
            unreadableCalendarSourceCount: snapshot.unreadableCalendarSourceCount
        )
    }

    /// Finds overlapping meetings and duplicate bookings across cached calendars inside `[start, end)`.
    public func findSchedulingConflicts(
        start: Date,
        end: Date,
        scope: MailboxToolCallerScope
    ) async throws -> [MailboxToolConflictSummary] {
        try await analyzeSchedulingConflicts(start: start, end: end, scope: scope).conflicts
    }

    /// Suggests open meeting slots inside `[start, end)` together with recurrence and source-read completeness.
    public func analyzeFreeSlots(
        start: Date,
        end: Date,
        durationMinutes: Int,
        workingHours: CalendarWorkingHours? = nil,
        bufferMinutes: Int = 0,
        maxSuggestions: Int = 5,
        scope: MailboxToolCallerScope
    ) async throws -> CalendarFreeSlotReport {
        try requireCalendarReadPermission(scope)
        guard durationMinutes > 0, durationMinutes <= 480 else {
            throw MailboxToolError.invalidArgument("Duration must be between 1 and 480 minutes.")
        }
        guard bufferMinutes >= 0, bufferMinutes <= 120 else {
            throw MailboxToolError.invalidArgument("Buffer must be between 0 and 120 minutes.")
        }
        let interval = try validatedCalendarInterval(start: start, end: end)
        let snapshot = await calendarProvider()
        let resolvedWorkingHours = workingHours ?? .standard(timeZone: timeZone())
        let rawReport = CalendarConflictAnalyzer.analyzeFreeSlots(
            events: snapshot.events,
            in: interval,
            duration: TimeInterval(durationMinutes * 60),
            workingHours: resolvedWorkingHours,
            bufferMinutes: bufferMinutes,
            maxSuggestions: min(max(1, maxSuggestions), 15),
            userEmails: snapshot.userEmails
        )
        if snapshot.unreadableCalendarSourceCount > 0 {
            // Suppress all slot suggestions when any calendar source could not be read
            // so Brev never recommends an occupied slot from an unreadable calendar.
            return CalendarFreeSlotReport(
                interval: interval,
                slots: [],
                incompleteSeries: rawReport.incompleteSeries,
                unreadableCalendarSourceCount: snapshot.unreadableCalendarSourceCount
            )
        }
        return rawReport
    }

    /// Suggests open meeting slots inside `[start, end)` after subtracting busy projected events.
    public func findFreeSlots(
        start: Date,
        end: Date,
        durationMinutes: Int,
        workingHours: CalendarWorkingHours? = nil,
        bufferMinutes: Int = 0,
        maxSuggestions: Int = 5,
        scope: MailboxToolCallerScope
    ) async throws -> [MeetingTimeSlot] {
        try await analyzeFreeSlots(
            start: start,
            end: end,
            durationMinutes: durationMinutes,
            workingHours: workingHours,
            bufferMinutes: bufferMinutes,
            maxSuggestions: maxSuggestions,
            scope: scope
        ).slots
    }

    /// Lists cached tasks, optionally including completed/cancelled items.
    public func listTasks(
        includeCompleted: Bool = false,
        scope: MailboxToolCallerScope
    ) async throws -> [MailboxToolTaskSummary] {
        try requireCalendarReadPermission(scope)
        let snapshot = await calendarProvider()
        return snapshot.tasks
            .filter { task in
                if includeCompleted { return true }
                return !task.isCompleted
            }
            .sorted { lhs, rhs in
                let left = lhs.due ?? .distantFuture
                let right = rhs.due ?? .distantFuture
                if left != right { return left < right }
                return lhs.id < rhs.id
            }
            .map { task in
                let effectiveStatus: PIMTaskStatus = (task.completedAt != nil && task.status != .cancelled)
                    ? .completed
                    : task.status
                return MailboxToolTaskSummary(
                    id: Self.safePIMRecordIdentifier(
                        id: task.id,
                        sourceID: task.sourceID,
                        collectionID: task.collectionID,
                        providerItemKey: task.providerItemKey
                    ),
                    sourceID: task.sourceID,
                    collectionID: Self.safeCollectionIdentifier(
                        collectionID: task.collectionID,
                        sourceID: task.sourceID
                    ),
                    listName: snapshot.taskListNamesByCollectionID[task.collectionID].map { Self.redactSignInCodes($0) },
                    title: Self.redactSignInCodes(task.title ?? ""),
                    notes: task.notes.map { Self.redactSignInCodes($0) },
                    due: task.due,
                    dueIsDateOnly: task.isDueDateOnly,
                    status: effectiveStatus
                )
            }
    }

    // MARK: - Shared Agent Memory Tools

    /// Reads the bounded persistent user memory summary allowed under `scope`.
    public func readUserMemory(
        category: AgentMemoryCategory? = nil,
        maxBytes: Int = AgentMemoryStore.defaultPromptMaxBytes,
        scope: MailboxToolCallerScope
    ) async throws -> (summary: String, entries: [AgentMemoryEntry]) {
        try requireMemoryReadPermission(scope)
        let current = now()
        let entries = try await memoryStore.entries(category: category, includeExpired: false, now: current)
        let summary = try await memoryStore.promptSummary(category: category, maxBytes: maxBytes, now: current)
        return (summary, entries)
    }

    /// Saves a persistent memory fact and returns a receipt distinguishing inserts from updates for lossless Undo.
    @discardableResult
    public func rememberFactWithReceipt(
        _ fact: String,
        category: AgentMemoryCategory,
        provenance: AgentMemoryProvenance = .userExplicit,
        readUntrustedContentInTurn: Bool = false,
        userExplicitlyApproved: Bool = false,
        expiresAt: Date? = nil,
        isPinned: Bool = false,
        scope: MailboxToolCallerScope
    ) async throws -> AgentMemoryMutationReceipt {
        try requireBuiltInScope(scope, toolName: "remember_fact")
        return try await memoryStore.rememberWithReceipt(
            fact,
            category: category,
            provenance: provenance,
            readUntrustedContentInTurn: readUntrustedContentInTurn,
            userExplicitlyApproved: userExplicitlyApproved,
            expiresAt: expiresAt,
            isPinned: isPinned,
            now: now()
        )
    }

    /// Saves a persistent memory fact (built-in assistant only; enforces secret & prompt-injection guards).
    @discardableResult
    public func rememberFact(
        _ fact: String,
        category: AgentMemoryCategory,
        provenance: AgentMemoryProvenance = .userExplicit,
        readUntrustedContentInTurn: Bool = false,
        userExplicitlyApproved: Bool = false,
        expiresAt: Date? = nil,
        isPinned: Bool = false,
        scope: MailboxToolCallerScope
    ) async throws -> AgentMemoryEntry {
        try await rememberFactWithReceipt(
            fact,
            category: category,
            provenance: provenance,
            readUntrustedContentInTurn: readUntrustedContentInTurn,
            userExplicitlyApproved: userExplicitlyApproved,
            expiresAt: expiresAt,
            isPinned: isPinned,
            scope: scope
        ).entry
    }

    /// Saves a plain-text draft for manual review in Brev (built-in assistant only; never sends mail).
    public func saveDraft(
        accountID: String,
        to: [String],
        cc: [String] = [],
        bcc: [String] = [],
        subject: String,
        bodyText: String,
        inReplyToMessageID: String? = nil,
        scope: MailboxToolCallerScope
    ) async throws -> Draft {
        try requireBuiltInScope(scope, toolName: "create_draft")
        let trimmedTo = to.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !trimmedTo.isEmpty else {
            throw MailboxToolError.invalidArgument("Provide at least one recipient.")
        }
        guard bodyText.utf8.count <= 64 * 1024 else {
            throw MailboxToolError.invalidArgument("Draft body exceeds 64 KiB limit.")
        }
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let escapedBody = bodyText
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
        let draft = Draft(
            id: UUID().uuidString,
            inReplyToMessageID: inReplyToMessageID,
            to: trimmedTo.map { Correspondent(email: $0) },
            cc: cc.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                .map { Correspondent(email: $0) },
            bcc: bcc.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                .map { Correspondent(email: $0) },
            subject: subject.trimmingCharacters(in: .whitespacesAndNewlines),
            htmlBody: "<div>\(escapedBody)</div>"
        )
        return try await backend.save(draft: draft)
    }

    /// Removes memory entries matching an `id` or text `query` (built-in assistant only).
    @discardableResult
    public func forgetFact(
        id: UUID? = nil,
        matchingQuery query: String? = nil,
        scope: MailboxToolCallerScope
    ) async throws -> Int {
        try requireBuiltInScope(scope, toolName: "forget_fact")
        if let id {
            return try await memoryStore.forget(id: id) ? 1 : 0
        }
        if let query {
            return try await memoryStore.forget(matchingQuery: query)
        }
        throw MailboxToolError.invalidArgument("Provide a memory ID or matching text to forget.")
    }

    /// Reverts a previous `rememberFactWithReceipt` call without deleting pre-existing updated facts.
    public func undoRememberFact(
        _ receipt: AgentMemoryMutationReceipt,
        scope: MailboxToolCallerScope
    ) async throws {
        try requireBuiltInScope(scope, toolName: "forget_fact")
        try await memoryStore.undoRemember(receipt)
    }

    // MARK: - Shared Sanitization, Timestamp & Coverage Helpers

    /// Composes a human-readable explanation of incomplete calendar coverage when either
    /// busy recurring series could not be projected or local calendar sources could not be read.
    public nonisolated static func calendarIncompleteCoverageReason(
        incompleteRecurrenceSeriesCount: Int,
        unreadableCalendarSourceCount: Int
    ) -> String? {
        var reasons: [String] = []
        if unreadableCalendarSourceCount > 0 {
            reasons.append(
                "\(unreadableCalendarSourceCount) local calendar source\(unreadableCalendarSourceCount == 1 ? "" : "s") could not be read"
            )
        }
        if incompleteRecurrenceSeriesCount > 0 {
            reasons.append(
                "\(incompleteRecurrenceSeriesCount) recurring calendar series could not be fully projected in this window"
            )
        }
        guard !reasons.isEmpty else { return nil }
        return reasons.joined(separator: " and ")
    }

    /// Strictly parses a complete RFC-3339 / ISO-8601 timestamp with explicit timezone offset
    /// (`Z`, `z`, `±HH:MM`, or `±HHMM`) and optional fractional seconds.
    /// Rejects trailing junk (e.g. `...Zjunk`) and out-of-range calendar dates (e.g. Feb 30).
    public nonisolated static func parseStrictISO8601Timestamp(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }

        let pattern =
            #"^(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?([Zz]|([+-])(\d{2}):?(\d{2}))$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                  in: trimmed,
                  range: NSRange(trimmed.startIndex ..< trimmed.endIndex, in: trimmed)
              )
        else { return nil }

        func captureInt(_ index: Int) -> Int? {
            let range = match.range(at: index)
            guard range.location != NSNotFound,
                  let swiftRange = Range(range, in: trimmed)
            else { return nil }
            return Int(trimmed[swiftRange])
        }

        guard let year = captureInt(1),
              let month = captureInt(2), (1 ... 12).contains(month),
              let day = captureInt(3), (1 ... 31).contains(day),
              let hour = captureInt(4), (0 ... 23).contains(hour),
              let minute = captureInt(5), (0 ... 59).contains(minute),
              let second = captureInt(6), (0 ... 59).contains(second)
        else { return nil }

        let nanoseconds: Int
        let fracRange = match.range(at: 7)
        if fracRange.location != NSNotFound, let swiftRange = Range(fracRange, in: trimmed) {
            let fracStr = String(trimmed[swiftRange])
            let padded = fracStr.padding(toLength: 9, withPad: "0", startingAt: 0)
            guard let ns = Int(padded) else { return nil }
            nanoseconds = ns
        } else {
            nanoseconds = 0
        }

        let offsetSeconds: Int
        let tzRange = match.range(at: 8)
        guard tzRange.location != NSNotFound, let tzSwiftRange = Range(tzRange, in: trimmed) else {
            return nil
        }
        let tzToken = trimmed[tzSwiftRange]
        if tzToken == "Z" || tzToken == "z" {
            offsetSeconds = 0
        } else {
            let signRange = match.range(at: 9)
            guard signRange.location != NSNotFound,
                  let signSwiftRange = Range(signRange, in: trimmed),
                  let offHour = captureInt(10), (0 ... 23).contains(offHour),
                  let offMinute = captureInt(11), (0 ... 59).contains(offMinute)
            else { return nil }
            let sign = trimmed[signSwiftRange] == "-" ? -1 : 1
            offsetSeconds = sign * (offHour * 3600 + offMinute * 60)
        }

        guard let timeZone = TimeZone(secondsFromGMT: offsetSeconds) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let wholeComponents = DateComponents(
            calendar: calendar,
            timeZone: timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        guard wholeComponents.isValidDate(in: calendar),
              let baseDate = calendar.date(from: wholeComponents)
        else { return nil }

        let check = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: baseDate)
        guard check.year == year,
              check.month == month,
              check.day == day,
              check.hour == hour,
              check.minute == minute,
              check.second == second
        else { return nil }

        return nanoseconds > 0
            ? baseDate.addingTimeInterval(TimeInterval(nanoseconds) / 1_000_000_000.0)
            : baseDate
    }

    /// Parses an optional JSON timestamp argument strictly: omitted/`nil`/`NSNull`/empty returns `nil`,
    /// valid RFC-3339 timestamps return `Date`, and malformed non-empty values throw `.invalidArgument`.
    public nonisolated static func parseOptionalStrictISO8601Timestamp(
        _ raw: Any?,
        field: String
    ) throws -> Date? {
        guard let raw, !(raw is NSNull) else { return nil }
        guard let text = raw as? String else {
            throw MailboxToolError.invalidArgument("Invalid ISO-8601 '\(field)' timestamp.")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let parsed = parseStrictISO8601Timestamp(trimmed) else {
            throw MailboxToolError.invalidArgument("Invalid ISO-8601 '\(field)' timestamp.")
        }
        return parsed
    }

    /// Fail-closed sign-in code and magic-link redactor shared across Mailbox Chat, `MailboxToolRuntime`,
    /// and `LocalMCPBroker` (ADR-0088 / ADR-0095).
    public nonisolated static func redactSignInCodes(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        if SignInCodeDetector.detect(in: text) != nil || containsFallbackSignInCredential(text) {
            return "[Redacted: sign-in code or verification link hidden per ADR-0088]"
        }
        let redacted = ProactiveTriageRedactor.redactSignInCodes(text)
        if redacted != text {
            return redacted
        }
        return text
    }

    private nonisolated static let fallbackCredentialPatterns: [String] = [
        #"(?i)\b(?:verification|verify|sign[- ]?in|log[- ]?in|one[- ]?time|passcode|otp|2fa|two[- ]factor|security|auth(?:entication)?|bekreftelses|engangs|innloggings)\s*(?:code|pin|token|kode)\b.{0,48}\b[A-Z0-9]{4,8}\b"#,
        #"(?i)\b\d{4,8}\b.{0,32}\b(?:verification|verify|sign[- ]?in|log[- ]?in|one[- ]?time|passcode|otp|bekreftelseskode|engangskode)\b"#,
        #"(?i)https?://\S*(?:magic[-_]?link|sign[-_]?in|log[-_]?in|verify|verification|auth|token=|code=|otp=|reset[-_]?password)\S*"#
    ]

    private nonisolated static func containsFallbackSignInCredential(_ text: String) -> Bool {
        fallbackCredentialPatterns.contains { pattern in
            text.range(of: pattern, options: .regularExpression) != nil
        }
    }

    /// Preserves distinct task, event, and collection identifiers (including clean CalDAV URLs)
    /// while failing closed on malformed DAV hrefs, stripping URL userinfo/query/fragment
    /// components (including non-UTF-8 percent escapes and pipe-split tails), and appending
    /// a deterministic SHA-256 tag whenever any component was modified.
    public nonisolated static func safeTaskIdentifier(_ rawID: String) -> String {
        let parts = safeTaskIdentifierParts(rawID)
        guard parts.modified else { return rawID }
        return "\(parts.value)#id-\(sha256IdentifierTag(rawID))"
    }

    private nonisolated static func sha256IdentifierTag(_ rawID: String) -> String {
        let digest = SHA256.hash(data: Data(rawID.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func hasURLSchemePrefix(_ text: String) -> Bool {
        text.range(
            of: #"^(?:[A-Za-z][A-Za-z0-9+.-]*://|(?:https?|caldavs?|davs?|webcals?|ftps?):)"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private nonisolated static func authorityContainsAt(_ urlString: String) -> Bool {
        let remainder: Substring
        if let range = urlString.range(of: "://") {
            remainder = urlString[range.upperBound...]
        } else if urlString.hasPrefix("//") {
            remainder = urlString.dropFirst(2)
        } else {
            return false
        }
        let authorityEnd = remainder.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? remainder.endIndex
        return remainder[..<authorityEnd].contains("@")
    }

    private nonisolated static func sanitizeIdentifierComponent(
        _ text: String
    ) -> (value: String, modified: Bool, truncatesTail: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != text,
           hasURLSchemePrefix(trimmed)
           || trimmed.hasPrefix("//")
           || text.contains("?")
           || text.contains("#")
           || text.contains("@") {
            return ("[sanitized-url]", true, true)
        }
        let isURLReference = hasURLSchemePrefix(text) || text.hasPrefix("//")
        if isURLReference {
            // Unencoded `|` and `\` are never valid in clean RFC 3986 DAV URLs and can hide split query/userinfo data.
            guard !text.contains("|"),
                  !text.contains("\\"),
                  var components = URLComponents(string: text)
            else {
                return ("[sanitized-url]", true, true)
            }
            let hasQueryOrFragment = components.percentEncodedQuery != nil
                || components.percentEncodedFragment != nil
                || components.query != nil
                || components.fragment != nil
                || text.contains("?")
                || text.contains("#")
            let hasUserInfo = components.percentEncodedUser != nil
                || components.percentEncodedPassword != nil
                || components.user != nil
                || components.password != nil
                || authorityContainsAt(text)
            if hasQueryOrFragment || hasUserInfo {
                components.percentEncodedUser = nil
                components.percentEncodedPassword = nil
                components.percentEncodedQuery = nil
                components.percentEncodedFragment = nil
                if let cleaned = components.string,
                   !cleaned.contains("?"),
                   !cleaned.contains("#"),
                   !cleaned.contains("|"),
                   !authorityContainsAt(cleaned) {
                    return (cleaned, true, hasQueryOrFragment)
                }
                return ("[sanitized-url]", true, true)
            }
            return (text, false, false)
        }
        if text.contains("?")
            || text.contains("#")
            || text.contains("://")
            || text.contains("|")
            || (text.contains("@") && text.contains(":"))
            || (text.contains("\\") && (text.contains("@") || text.contains(":"))) {
            return ("[sanitized-url]", true, true)
        }
        return (text, false, false)
    }

    private nonisolated static func safeTaskIdentifierParts(_ rawID: String) -> (value: String, modified: Bool) {
        let parts = rawID.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        for index in parts.indices {
            let segment = parts[index]
            let isURLRef = hasURLSchemePrefix(segment) || segment.hasPrefix("//")
            if !isURLRef,
               !segment.hasPrefix("/"),
               segment.contains("@"),
               segment.contains("/") || segment.contains(":") {
                return ("[sanitized-url]", true)
            }
            if isURLRef,
               let components = URLComponents(string: segment),
               components.path.isEmpty,
               index + 1 < parts.count {
                let next = parts[index + 1]
                if !(hasURLSchemePrefix(next) || next.hasPrefix("//")), next.contains("@") {
                    return ("[sanitized-url]", true)
                }
            }
        }

        var modified = false
        var sanitizedParts: [String] = []
        for text in parts {
            let result = sanitizeIdentifierComponent(text)
            sanitizedParts.append(result.value)
            if result.modified {
                modified = true
            }
            if result.truncatesTail {
                break
            }
        }
        guard modified else { return (rawID, false) }
        return (sanitizedParts.joined(separator: "|"), true)
    }

    private nonisolated static func safeCollectionParts(
        collectionID: String,
        sourceID: String
    ) -> (value: String, modified: Bool) {
        if !sourceID.isEmpty, collectionID.hasPrefix("\(sourceID)|") {
            let providerKey = String(collectionID.dropFirst(sourceID.count + 1))
            let safeSource = sanitizeIdentifierComponent(sourceID)
            let safeKey = sanitizeIdentifierComponent(providerKey)
            if !safeSource.modified, !safeKey.modified {
                return (collectionID, false)
            }
            return ("\(safeSource.value)|\(safeKey.value)", true)
        }
        return safeTaskIdentifierParts(collectionID)
    }

    private nonisolated static func safeCollectionIdentifier(
        collectionID: String,
        sourceID: String
    ) -> String {
        let parts = safeCollectionParts(collectionID: collectionID, sourceID: sourceID)
        guard parts.modified else { return collectionID }
        return "\(parts.value)#id-\(sha256IdentifierTag(collectionID))"
    }

    private nonisolated static func safePIMRecordIdentifierParts(
        id: String,
        sourceID: String,
        collectionID: String,
        providerItemKey: String
    ) -> (value: String, modified: Bool) {
        if id == "\(collectionID)|\(providerItemKey)" {
            let safeCollection = safeCollectionParts(collectionID: collectionID, sourceID: sourceID)
            let safeItem = sanitizeIdentifierComponent(providerItemKey)
            if !safeCollection.modified, !safeItem.modified {
                return (id, false)
            }
            return ("\(safeCollection.value)|\(safeItem.value)", true)
        }
        if !providerItemKey.isEmpty, id.hasSuffix("|\(providerItemKey)") {
            let prefix = String(id.dropLast(providerItemKey.count + 1))
            let safePrefix = safeTaskIdentifierParts(prefix)
            let safeItem = sanitizeIdentifierComponent(providerItemKey)
            if !safePrefix.modified, !safeItem.modified {
                return (id, false)
            }
            return ("\(safePrefix.value)|\(safeItem.value)", true)
        }
        return safeTaskIdentifierParts(id)
    }

    private nonisolated static func safePIMRecordIdentifier(
        id: String,
        sourceID: String,
        collectionID: String,
        providerItemKey: String
    ) -> String {
        let parts = safePIMRecordIdentifierParts(
            id: id,
            sourceID: sourceID,
            collectionID: collectionID,
            providerItemKey: providerItemKey
        )
        guard parts.modified else { return id }
        return "\(parts.value)#id-\(sha256IdentifierTag(id))"
    }

    private nonisolated static func safeOccurrenceIdentifier(
        occurrence: PIMEventOccurrence,
        safeEventParts: (value: String, modified: Bool),
        safeEventID: String
    ) -> String {
        let event = occurrence.event
        if occurrence.id == event.id {
            return safeEventID
        }
        if occurrence.id.hasPrefix("\(event.id)|occ|") {
            let suffix = String(occurrence.id.dropFirst(event.id.count))
            let isCleanSuffix = !suffix.contains("?")
                && !suffix.contains("#")
                && !suffix.contains("@")
                && !suffix.contains("://")
                && !suffix.contains("//")
            if isCleanSuffix {
                guard safeEventParts.modified else { return occurrence.id }
                return "\(safeEventParts.value)\(suffix)#id-\(sha256IdentifierTag(occurrence.id))"
            }
        }
        return safeTaskIdentifier(occurrence.id)
    }

    /// Extracts plain text from a `MessageBody`, stripping scripts/styles/HTML markup and capping UTF-8 bytes.
    public nonisolated static func sanitizedPlainText(from body: MessageBody) -> String {
        if let plain = body.plainText?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
            return plain
        }
        guard let html = body.html else { return "" }
        return html
            .replacingOccurrences(of: #"(?is)<(script|style)[^>]*>.*?</\1>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?s)<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Formats a `Correspondent` as `"Display Name <email>"` or bare email.
    public nonisolated static func formatCorrespondent(_ correspondent: Correspondent) -> String {
        if let name = correspondent.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return "\(name) <\(correspondent.email)>"
        }
        return correspondent.email
    }

    // MARK: - Private Authorization & Matching Helpers

    private func authorizedBackends(for scope: MailboxToolCallerScope) throws -> [any MailBackend] {
        switch scope {
        case .builtInAssistant(let allowedAccountIDs):
            let all = backendsProvider()
            guard let allowedAccountIDs else { return all }
            return all.filter { allowedAccountIDs.contains($0.account.id) }
        case .externalAgent(let settings):
            guard settings.isEnabled else {
                throw MailboxToolError.disabled("Agent access is disabled in Brev Settings → AI → Use Brev from other AI apps.")
            }
            return backendsProvider().filter { settings.isAccountEnabled($0.account.id) }
        }
    }

    private func resolveBackend(
        accountID: String,
        scope: MailboxToolCallerScope
    ) throws -> any MailBackend {
        let trimmed = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MailboxToolError.invalidArgument("Missing required argument 'account_id'.")
        }
        let authorized = try authorizedBackends(for: scope)
        guard let backend = authorized.first(where: { $0.account.id == trimmed }) else {
            throw MailboxToolError.accountUnavailable
        }
        return backend
    }

    private func requireBuiltInScope(_ scope: MailboxToolCallerScope, toolName: String) throws {
        guard case .builtInAssistant = scope else {
            throw MailboxToolError.scopeNotPermitted("Tool '\(toolName)' is not exposed to external agents.")
        }
    }

    private func requireCalendarReadPermission(_ scope: MailboxToolCallerScope) throws {
        switch scope {
        case .builtInAssistant:
            return
        case .externalAgent(let settings):
            guard settings.isEnabled else {
                throw MailboxToolError.disabled("Agent access is disabled in Brev Settings → AI → Use Brev from other AI apps.")
            }
            guard settings.canReadCalendarAndTasks else {
                throw MailboxToolError.disabled(
                    "Calendar & Tasks access for external agents is turned off in Brev Settings → AI → Use Brev from other AI apps."
                )
            }
        }
    }

    private func requireMemoryReadPermission(_ scope: MailboxToolCallerScope) throws {
        switch scope {
        case .builtInAssistant:
            return
        case .externalAgent(let settings):
            guard settings.isEnabled else {
                throw MailboxToolError.disabled("Agent access is disabled in Brev Settings → AI → Use Brev from other AI apps.")
            }
            guard settings.canReadAgentMemory else {
                throw MailboxToolError.disabled(
                    "Agent memory sharing for external agents is turned off in Brev Settings → AI → Use Brev from other AI apps."
                )
            }
        }
    }

    private func validatedCalendarInterval(start: Date, end: Date) throws -> DateInterval {
        guard end > start else {
            throw MailboxToolError.invalidArgument("Calendar 'end' must be later than 'start'.")
        }
        let maxDuration = TimeInterval(Self.maxCalendarRangeDays * 86400)
        guard end.timeIntervalSince(start) <= maxDuration else {
            throw MailboxToolError.invalidArgument(
                "Calendar queries are bounded to \(Self.maxCalendarRangeDays) days per call."
            )
        }
        return DateInterval(start: start, end: end)
    }

    private static func matchedSenderHeaders(
        in backend: any MailBackend,
        folders: [Folder],
        senderEmail: String?,
        senderDomain: String?,
        folderID: String?,
        olderThanDays: Int?,
        allowTrashFolderOnly: Bool = false,
        now: Date
    ) async throws -> [MessageHeader] {
        let excludedFolderIDs = Set(folders.filter { $0.role == .trash || $0.role == .spam }.map(\.id))
        let trashFolderIDs = Set(folders.filter { $0.role == .trash }.map(\.id))
        let trimmedFolderID = nonEmptyTrimmed(folderID)
        if allowTrashFolderOnly {
            guard let trimmedFolderID, trashFolderIDs.contains(trimmedFolderID) else {
                throw MailboxToolError.invalidArgument(
                    "Permanent deletion is only guaranteed for messages already in Trash."
                )
            }
        } else if let trimmedFolderID, excludedFolderIDs.contains(trimmedFolderID) {
            throw MailboxToolError.excludedFolder("Targeting Trash or Spam is excluded.")
        }

        let maxCleanupAgeDays = 36500 // 100 years; prevents signed integer overflow and invalid Date.distantPast ranges.
        let cutoffDate: Date?
        if let days = olderThanDays {
            guard days >= 1, days <= maxCleanupAgeDays else {
                throw MailboxToolError.invalidArgument(
                    "older_than_days must be between 1 and \(maxCleanupAgeDays)."
                )
            }
            let candidate = now.addingTimeInterval(-Double(days) * 86400)
            guard candidate >= Date.distantPast else {
                throw MailboxToolError.invalidArgument(
                    "older_than_days produces a cutoff outside the supported date range."
                )
            }
            cutoffDate = candidate
        } else {
            cutoffDate = nil
        }
        let dateRange = cutoffDate.map { Date.distantPast ... $0 }
        let searchSenderToken = senderEmail ?? senderDomain

        let excludedIDs: Set<MessageHeader.ID> = if allowTrashFolderOnly {
            []
        } else {
            try await excludedMessageIDs(in: folders, backend: backend)
        }
        let candidates = try await backend.search(SearchQuery(
            text: "",
            folderID: trimmedFolderID,
            from: searchSenderToken,
            dateRange: dateRange,
            execution: .cacheOnly
        ))

        var seen = Set<MessageHeader.ID>()
        return candidates
            .filter { header in
                // Moving the only copy of a draft to Trash would erase it.
                guard !header.isOnlyOnThisDevice else { return false }
                if allowTrashFolderOnly {
                    guard trashFolderIDs.contains(header.folderID) else { return false }
                } else {
                    guard !excludedFolderIDs.contains(header.folderID),
                          !excludedIDs.contains(header.id)
                    else { return false }
                }
                let headerEmail = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if let senderEmail, headerEmail != senderEmail {
                    return false
                }
                if let senderDomain {
                    let parts = headerEmail.split(separator: "@", maxSplits: 1)
                    guard parts.count == 2, String(parts[1]) == senderDomain else { return false }
                }
                if let cutoffDate, header.date > cutoffDate {
                    return false
                }
                return seen.insert(header.id).inserted
            }
            .sorted { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date > rhs.date }
                return lhs.id < rhs.id
            }
    }

    private static func excludedMessageIDs(
        in folders: [Folder],
        backend: any MailBackend
    ) async throws -> Set<MessageHeader.ID> {
        var excluded: Set<MessageHeader.ID> = []
        for folder in folders where folder.role == .trash || folder.role == .spam {
            let matches = try await backend.search(SearchQuery(
                text: "",
                folderID: folder.id,
                execution: .cacheOnly
            ))
            for header in matches {
                excluded.insert(header.id)
            }
        }
        return excluded
    }

    private static func findHeaders(
        messageIDs: Set<String>,
        in backend: any MailBackend,
        folders: [Folder],
        excludedFolderIDs: Set<Folder.ID>,
        excludedMessageIDs: Set<MessageHeader.ID>
    ) async throws -> [String: MessageHeader] {
        guard !messageIDs.isEmpty else { return [:] }
        var remaining = messageIDs
        var resolved: [String: MessageHeader] = [:]
        for folder in folders where folder.role != .trash && folder.role != .spam {
            let matches = try await backend.search(SearchQuery(
                text: "",
                folderID: folder.id,
                execution: .cacheOnly
            ))
            for header in matches where remaining.contains(header.id) {
                resolved[header.id] = header
                remaining.remove(header.id)
            }
            if remaining.isEmpty { break }
        }
        if !remaining.isEmpty {
            let unscoped = try await backend.search(SearchQuery(text: "", folderID: nil, execution: .cacheOnly))
            for header in unscoped where remaining.contains(header.id)
                && !excludedFolderIDs.contains(header.folderID)
                && !excludedMessageIDs.contains(header.id) {
                resolved[header.id] = header
                remaining.remove(header.id)
            }
        }
        return resolved
    }

    private static func matchesPostFilters(
        _ header: MessageHeader,
        filter: MailboxToolSearchFilter,
        dateRange: ClosedRange<Date>?
    ) -> Bool {
        if let folderID = nonEmptyTrimmed(filter.folderID), header.folderID != folderID { return false }
        if filter.mailScope?.matches(header) == false { return false }
        if let exactFrom = nonEmptyTrimmed(filter.exactFromEmail)?.lowercased() {
            let normalizedSender = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalizedSender != exactFrom { return false }
        }
        if let from = nonEmptyTrimmed(filter.from)?.lowercased() {
            let match = header.from.email.lowercased().contains(from)
                || (header.from.name?.lowercased().contains(from) == true)
            if !match { return false }
        }
        if let to = nonEmptyTrimmed(filter.to)?.lowercased() {
            let match = (header.to + header.cc).contains { person in
                person.email.lowercased().contains(to) || (person.name?.lowercased().contains(to) == true)
            }
            if !match { return false }
        }
        if let subject = nonEmptyTrimmed(filter.subject)?.lowercased(),
           !header.subject.lowercased().contains(subject) {
            return false
        }
        if let dateRange, !dateRange.contains(header.date) {
            return false
        }
        if let isUnread = filter.isUnread, header.isRead == isUnread {
            return false
        }
        if let isFlagged = filter.isFlagged, header.isFlagged != isFlagged {
            return false
        }
        if let hasAttachments = filter.hasAttachments, header.hasAttachments != hasAttachments {
            return false
        }
        return true
    }

    private static func makeSummary(from header: MessageHeader) -> MailboxToolMessageSummary {
        MailboxToolMessageSummary(
            id: header.id,
            threadID: header.threadID,
            folderID: header.folderID,
            from: formatCorrespondent(header.from),
            fromEmail: header.from.email,
            to: header.to.map(formatCorrespondent),
            subject: redactSignInCodes(header.subject),
            snippet: redactSignInCodes(header.snippet),
            date: header.date,
            isRead: header.isRead,
            isFlagged: header.isFlagged,
            hasAttachments: header.hasAttachments
        )
    }

    private static func makeMessageDetail(
        header: MessageHeader,
        body: MessageBody,
        maxBytes: Int
    ) -> MailboxToolMessageDetail {
        let rawPlain = sanitizedPlainText(from: body)
        let safeBody = redactSignInCodes(rawPlain)
        let (bounded, truncated) = truncateUTF8(safeBody, maxBytes: maxBytes)
        let attachments = body.attachments.map { attachment in
            MailboxToolAttachmentSummary(
                name: attachment.name,
                mimeType: attachment.mimeType,
                sizeBytes: attachment.sizeBytes
            )
        }
        return MailboxToolMessageDetail(
            id: header.id,
            threadID: header.threadID,
            folderID: header.folderID,
            from: formatCorrespondent(header.from),
            fromEmail: header.from.email,
            to: header.to.map(formatCorrespondent),
            cc: header.cc.map(formatCorrespondent),
            subject: redactSignInCodes(header.subject),
            date: header.date,
            bodyText: bounded,
            isBodyTruncated: truncated,
            attachments: attachments
        )
    }

    private static func makeCalendarSummary(
        from occurrence: PIMEventOccurrence,
        names: [PIMCollection.ID: String]
    ) -> MailboxToolCalendarEventSummary {
        let event = occurrence.event
        let safeEventParts = safePIMRecordIdentifierParts(
            id: event.id,
            sourceID: event.sourceID,
            collectionID: event.collectionID,
            providerItemKey: event.providerItemKey
        )
        let safeEventID = safeEventParts.modified
            ? "\(safeEventParts.value)#id-\(sha256IdentifierTag(event.id))"
            : event.id
        let safeOccurrenceID = safeOccurrenceIdentifier(
            occurrence: occurrence,
            safeEventParts: safeEventParts,
            safeEventID: safeEventID
        )
        return MailboxToolCalendarEventSummary(
            id: safeOccurrenceID,
            eventID: safeEventID,
            sourceID: event.sourceID,
            collectionID: safeCollectionIdentifier(
                collectionID: event.collectionID,
                sourceID: event.sourceID
            ),
            calendarName: names[event.collectionID].map { redactSignInCodes($0) },
            title: redactSignInCodes(event.summary ?? ""),
            start: occurrence.start,
            end: occurrence.end,
            isAllDay: event.isAllDay,
            location: event.location.map { redactSignInCodes($0) },
            attendees: event.attendees.map { attendee in
                if let name = attendee.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    return "\(name) <\(attendee.email)>"
                }
                return attendee.email
            },
            status: event.status
        )
    }

    private static func nonEmptyTrimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedEmail(_ value: String?) -> String? {
        guard let trimmed = nonEmptyTrimmed(value)?.lowercased(),
              trimmed.contains("@")
        else { return nil }
        return trimmed
    }

    private static func normalizedDomain(_ value: String?) -> String? {
        guard var trimmed = nonEmptyTrimmed(value)?.lowercased() else { return nil }
        if trimmed.hasPrefix("@") {
            trimmed = String(trimmed.dropFirst())
        }
        guard !trimmed.isEmpty, trimmed.contains("."), !trimmed.contains("@") else { return nil }
        return trimmed
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> (text: String, isTruncated: Bool) {
        guard maxBytes > 0 else { return ("", !text.isEmpty) }
        guard text.utf8.count > maxBytes else { return (text, false) }

        let suffix = "…"
        let budget = max(0, maxBytes - suffix.utf8.count)
        var result = ""
        var used = 0
        for scalar in text.unicodeScalars {
            let size = String(scalar).utf8.count
            if used + size > budget { break }
            result.unicodeScalars.append(scalar)
            used += size
        }
        return (result + suffix, true)
    }

    // MARK: - Smart Workflows (Slice 7: Meeting Prep, Commitments, Invoice Radar, Rule/Smart-View Proposals)

    /// Collects deduplicated locally cached headers across non-Trash, non-Spam folders strictly using
    /// `SearchExecution.cacheOnly` and excluding multi-label messages that also carry Trash or Spam.
    /// Fails closed if Trash/Spam exclusion lookup throws so multi-label Trash/Spam messages never leak.
    private func collectCachedEligibleHeaders(
        in backend: any MailBackend,
        folders: [Folder],
        restrictedFolderID: Folder.ID? = nil,
        restrictedSenderEmail: String? = nil
    ) async throws -> (headers: [MessageHeader], excludedFolderIDs: Set<Folder.ID>, sourceID: MailSourceID) {
        let excludedFolders = folders.filter { $0.role == .trash || $0.role == .spam }
        let excludedFolderIDs = Set(excludedFolders.map(\.id))
        let resolvedSourceID = await (try? backend.currentMailbox()).map { backend.sourceID(for: $0) }
            ?? MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)

        let eligibleFolders: [Folder]
        if let restrictedFolderID {
            guard let target = folders.first(where: { $0.id == restrictedFolderID }),
                  target.role != .trash,
                  target.role != .spam
            else {
                return ([], excludedFolderIDs, resolvedSourceID)
            }
            eligibleFolders = [target]
        } else {
            eligibleFolders = folders.filter { $0.role != .trash && $0.role != .spam }
        }

        let excludedMessageIDs = try await Self.excludedMessageIDs(in: folders, backend: backend)
        let normalizedRestrictedSender = restrictedSenderEmail?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        var seenMessageIDs = Set<MessageHeader.ID>()
        var cachedHeaders: [MessageHeader] = []
        for folder in eligibleFolders {
            let page = try await backend.search(
                SearchQuery(text: "", folderID: folder.id, execution: .cacheOnly)
            )
            for header in page {
                guard !excludedFolderIDs.contains(header.folderID),
                      !excludedMessageIDs.contains(header.id),
                      seenMessageIDs.insert(header.id).inserted
                else { continue }
                if let restrictedFolderID, header.folderID != restrictedFolderID {
                    continue
                }
                if let normalizedRestrictedSender, !normalizedRestrictedSender.isEmpty {
                    let fromEmail = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard fromEmail == normalizedRestrictedSender else { continue }
                }
                cachedHeaders.append(header)
            }
        }
        return (cachedHeaders, excludedFolderIDs, resolvedSourceID)
    }

    /// Builds cache-only preparation briefs for upcoming meetings within `[start, end)` together
    /// with report-level recurrence and local calendar source coverage completeness (zero network).
    public func analyzeMeetingBriefs(
        accountID: String,
        start: Date,
        end: Date,
        restrictedFolderID: Folder.ID? = nil,
        restrictedSenderEmail: String? = nil,
        scope: MailboxToolCallerScope
    ) async throws -> MeetingPrepBriefReport {
        try requireCalendarReadPermission(scope)
        let window = try validatedCalendarInterval(start: start, end: end)
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let snapshot = await calendarProvider()
        let occurrences = Self.projectActiveOccurrences(
            from: snapshot.events,
            in: window,
            timeZone: timeZone()
        )
        let report = CalendarConflictAnalyzer.analyze(
            events: snapshot.events,
            in: window,
            userEmails: snapshot.userEmails
        )
        let incompleteRecurrenceCount = Self.blockingIncompleteRecurrenceSeriesCount(
            in: report,
            interval: window,
            userEmails: snapshot.userEmails
        )
        let unreadableCalendarSourceCount = snapshot.unreadableCalendarSourceCount
        let briefs: [MeetingPrepBrief]
        if occurrences.isEmpty {
            briefs = []
        } else {
            let folders = try await backend.cachedFolders()
            let collected = try await collectCachedEligibleHeaders(
                in: backend,
                folders: folders,
                restrictedFolderID: restrictedFolderID,
                restrictedSenderEmail: restrictedSenderEmail
            )
            briefs = occurrences.prefix(8).map { occurrence in
                MeetingPrepBriefBuilder.build(
                    for: occurrence,
                    cachedHeaders: collected.headers,
                    excludedFolderIDs: collected.excludedFolderIDs,
                    tasks: snapshot.tasks,
                    conflicts: report.allConflicts,
                    userEmails: snapshot.userEmails,
                    incompleteRecurrenceSeriesCount: incompleteRecurrenceCount,
                    unreadableCalendarSourceCount: unreadableCalendarSourceCount
                )
            }
        }
        return MeetingPrepBriefReport(
            briefs: briefs,
            incompleteRecurrenceSeriesCount: incompleteRecurrenceCount,
            unreadableCalendarSourceCount: unreadableCalendarSourceCount
        )
    }

    /// Builds cache-only preparation briefs for upcoming meetings within `[start, end)` (zero network).
    public func prepareMeetingBriefs(
        accountID: String,
        start: Date,
        end: Date,
        restrictedFolderID: Folder.ID? = nil,
        restrictedSenderEmail: String? = nil,
        scope: MailboxToolCallerScope
    ) async throws -> [MeetingPrepBrief] {
        try await analyzeMeetingBriefs(
            accountID: accountID,
            start: start,
            end: end,
            restrictedFolderID: restrictedFolderID,
            restrictedSenderEmail: restrictedSenderEmail,
            scope: scope
        ).briefs
    }

    /// Extracts recent self-commitments and incoming asks from cached mail (zero network).
    public func extractCommitments(
        accountID: String,
        limit: Int = 20,
        restrictedFolderID: Folder.ID? = nil,
        restrictedSenderEmail: String? = nil,
        scope: MailboxToolCallerScope
    ) async throws -> [ExtractedCommitment] {
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let folders = try await backend.cachedFolders()
        let sentFolderIDs = Set(folders.filter { $0.role == .sent }.map(\.id))
        let userEmail = backend.account.emailAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let collected = try await collectCachedEligibleHeaders(
            in: backend,
            folders: folders,
            restrictedFolderID: restrictedFolderID,
            restrictedSenderEmail: restrictedSenderEmail
        )
        let cappedLimit = max(1, min(limit, 50))

        var commitments: [ExtractedCommitment] = []
        for header in collected.headers.sorted(by: { $0.date > $1.date }).prefix(80) {
            let isFromUser = sentFolderIDs.contains(header.folderID)
                || header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == userEmail
            let found = CommitmentExtractor.extract(
                from: header,
                sourceID: collected.sourceID,
                isFromUser: isFromUser
            )
            commitments.append(contentsOf: found)
            if commitments.count >= cappedLimit { break }
        }
        return Array(commitments.prefix(cappedLimit))
    }

    /// Scans locally cached mail for payment failures, due invoices, and receipts (zero network).
    public func scanInvoicesAndReceipts(
        accountID: String,
        restrictedFolderID: Folder.ID? = nil,
        restrictedSenderEmail: String? = nil,
        scope: MailboxToolCallerScope
    ) async throws -> (items: [InvoiceRadarItem], filingProposal: ReceiptFilingProposal?) {
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let folders = try await backend.cachedFolders()
        let collected = try await collectCachedEligibleHeaders(
            in: backend,
            folders: folders,
            restrictedFolderID: restrictedFolderID,
            restrictedSenderEmail: restrictedSenderEmail
        )
        let items = InvoiceRadar.scan(
            headers: collected.headers,
            excludedFolderIDs: collected.excludedFolderIDs,
            sourceID: collected.sourceID
        )
        let filing = InvoiceRadar.proposeReceiptFiling(items: items, folders: folders)
        return (items, filing)
    }

    /// Executes a user-confirmed reversible receipt-filing proposal, recording completed moves on `UndoQueue`
    /// only when every moved batch returned a concrete provider undo receipt.
    public func executeReceiptFiling(
        accountID: String,
        proposal: ReceiptFilingProposal,
        undoQueue: UndoQueue?,
        scope: MailboxToolCallerScope
    ) async throws -> (movedCount: Int, failedCount: Int, undoRegistered: Bool) {
        try requireBuiltInScope(scope, toolName: "file_receipts")
        let backend = try resolveBackend(accountID: accountID, scope: scope)
        let folders = try await backend.folders()
        let foldersByID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        let sourceID = await (try? backend.currentMailbox()).map { backend.sourceID(for: $0) }
            ?? MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
        let label = String(localized: "Moved receipts to \(proposal.targetFolder.name)", bundle: .module)

        var movedCount = 0
        var failedCount = 0
        var undoRegistered = false
        let grouped = Dictionary(grouping: proposal.items, by: \.header.folderID)
        let movableFolderIDs = grouped.keys.sorted().filter { $0 != proposal.targetFolder.id }

        if let undoQueue {
            var receipts: [MailMoveUndo] = []
            var missingUndoCount = 0
            let lease = undoQueue.beginMutation()
            defer {
                if !receipts.isEmpty, missingUndoCount == 0 {
                    undoQueue.registerMoves(receipts.map(Optional.some), description: label, lease: lease)
                }
                undoQueue.endMutation(lease)
            }
            for folderID in movableFolderIDs {
                let ids = grouped[folderID, default: []].map(\.header.id)
                guard !ids.isEmpty else { continue }
                let sourceFolder = foldersByID[folderID] ?? Folder(id: folderID, name: folderID, role: .custom)
                do {
                    if let receipt = try await backend.moveWithUndo(
                        messageIDs: ids,
                        from: sourceFolder,
                        to: proposal.targetFolder,
                        sourceID: sourceID
                    ) {
                        receipts.append(receipt)
                    } else {
                        missingUndoCount += ids.count
                    }
                    movedCount += ids.count
                } catch {
                    failedCount += ids.count
                }
            }
            undoRegistered = !receipts.isEmpty && missingUndoCount == 0
        } else {
            for folderID in movableFolderIDs {
                let ids = grouped[folderID, default: []].map(\.header.id)
                guard !ids.isEmpty else { continue }
                do {
                    try await backend.move(messageIDs: ids, to: proposal.targetFolder)
                    movedCount += ids.count
                } catch {
                    failedCount += ids.count
                }
            }
        }
        return (movedCount, failedCount, undoRegistered)
    }

    /// Proposes a validated non-destructive local mail rule (never saved until explicit user confirmation).
    public func proposeMailRule(
        name: String,
        senderContains: String? = nil,
        subjectContains: String? = nil,
        hasAttachment: Bool = false,
        isUnread: Bool = false,
        actions: [ServerRuleAction],
        scope: MailboxToolCallerScope
    ) throws -> MailboxRuleProposal {
        try requireBuiltInScope(scope, toolName: "propose_mail_rule")
        return try MailboxAutomationProposalBuilder.buildRuleProposal(
            name: name,
            senderContains: senderContains,
            subjectContains: subjectContains,
            hasAttachment: hasAttachment,
            isUnread: isUnread,
            actions: actions
        )
    }

    /// Proposes a validated Smart Mailbox view (never saved until explicit user confirmation).
    public func proposeSmartMailbox(
        name: String,
        text: String = "",
        from: String? = nil,
        hasAttachment: Bool? = nil,
        isUnread: Bool? = nil,
        isStarred: Bool? = nil,
        scope: MailboxToolCallerScope
    ) throws -> MailboxSmartMailboxProposal {
        try requireBuiltInScope(scope, toolName: "propose_smart_mailbox")
        return try MailboxAutomationProposalBuilder.buildSmartMailboxProposal(
            name: name,
            text: text,
            from: from,
            hasAttachment: hasAttachment,
            isUnread: isUnread,
            isStarred: isStarred
        )
    }
}
