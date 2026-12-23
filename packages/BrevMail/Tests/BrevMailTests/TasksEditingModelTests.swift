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
@testable import BrevMail
import Foundation
import Testing

/// Authoring-model coverage for the Tasks surface (ADR-0072 #12):
/// writable-target resolution, create/update/delete dispatch, the
/// cross-list move path, completion toggling, and error surfacing.
@Suite("TasksEditingModel")
@MainActor
struct TasksEditingModelTests {
    // MARK: - In-memory doubles

    private actor SourceStore: PIMSourceStore {
        var records: [PIMSource] = []

        func allSources() async throws -> [PIMSource] { records }

        func save(_ source: PIMSource) async throws {
            if let index = records.firstIndex(where: { $0.id == source.id }) {
                records[index] = source
            } else {
                records.append(source)
            }
        }

        func deleteSource(id: PIMSource.ID) async throws {
            records.removeAll { $0.id == id }
        }
    }

    private actor CredentialStore: CalDAVCredentialStore {
        func credential(for account: String) async throws -> CalDAVCredential? {
            nil
        }

        func setCredential(
            _ credential: CalDAVCredential,
            for account: String
        ) async throws {}

        func deleteCredential(for account: String) async throws {}
    }

    private actor LocalDataStore: PIMSourceLocalDataStore {
        func deleteSyncAndDraftData(for sourceID: PIMSource.ID) async throws {}
        func deleteCachedContent(for sourceID: PIMSource.ID) async throws {}
        func markCacheDisconnected(for sourceID: PIMSource.ID) async throws {}
    }

    private actor CollectionStore: PIMCollectionStore {
        var records: [PIMSource.ID: [PIMCollection]] = [:]

        func collections(
            for sourceID: PIMSource.ID
        ) async throws -> [PIMCollection] {
            records[sourceID] ?? []
        }

        func saveCollections(
            _ collections: [PIMCollection],
            for sourceID: PIMSource.ID
        ) async throws {
            records[sourceID] = collections
        }

        func deleteCollections(for sourceID: PIMSource.ID) async throws {
            records[sourceID] = nil
        }
    }

    /// Records every mutation the model dispatches; canWrite mirrors
    /// the real service's capability + provider + read-only rule.
    private final class RecordingWriter: TaskWriting,
        @unchecked Sendable {
        enum Call: Equatable {
            case create(PIMTask, PIMCollection.ID)
            case update(PIMTask)
            case delete(PIMTask)
            case move(PIMTask, PIMCollection.ID)
        }

        private(set) var calls: [Call] = []
        var offlineWriteQueue: PIMOfflineWriteQueue?

        func canWrite(
            source: PIMSource,
            collection: PIMCollection
        ) -> Bool {
            source.enabledCapabilities.contains(.write)
                && !collection.isReadOnly
                && [PIMSourceProvider.google, .calDAV]
                .contains(source.provider)
        }

        func create(
            _ task: PIMTask,
            in collection: PIMCollection,
            source: PIMSource
        ) async throws -> PIMTask {
            calls.append(.create(task, collection.id))
            return task
        }

        func update(
            _ task: PIMTask,
            in collection: PIMCollection,
            source: PIMSource
        ) async throws -> PIMTask {
            calls.append(.update(task))
            return task
        }

        func delete(
            _ task: PIMTask,
            in collection: PIMCollection,
            source: PIMSource
        ) async throws {
            calls.append(.delete(task))
        }

        func move(
            _ task: PIMTask,
            to target: PIMCollection,
            in collection: PIMCollection,
            source: PIMSource
        ) async throws -> PIMTask {
            calls.append(.move(task, target.id))
            return task
        }
    }

    // MARK: - Fixtures

    private nonisolated static let fixedNow = Date(
        timeIntervalSince1970: 1_800_000_000
    )

    private static func source(
        id: String,
        provider: PIMSourceProvider = .calDAV,
        writable: Bool = true
    ) -> PIMSource {
        PIMSource(
            id: id,
            kind: .tasks,
            provider: provider,
            displayName: id,
            enabledCapabilities: writable ? [.read, .write] : [.read],
            status: .ready,
            createdAt: fixedNow,
            updatedAt: fixedNow
        )
    }

    private static func collection(
        id: String,
        sourceID: String,
        isReadOnly: Bool = false,
        isPrimary: Bool = false
    ) -> PIMCollection {
        PIMCollection(
            id: id,
            sourceID: sourceID,
            kind: .tasks,
            displayName: id,
            colorHex: nil,
            isReadOnly: isReadOnly,
            isPrimary: isPrimary,
            supportsSyncToken: true,
            providerKey: id,
            providerVersion: nil,
            isVisible: true,
            updatedAt: fixedNow
        )
    }

    private static func task(
        id: String = "t1",
        sourceID: String = "s1",
        collectionID: String = "list1",
        status: PIMTaskStatus = .needsAction
    ) -> PIMTask {
        PIMTask(
            id: id,
            sourceID: sourceID,
            collectionID: collectionID,
            providerItemKey: "https://dav.example.com/t/" + id + ".ics",
            uid: "uid-" + id + "@brev",
            title: "Write tests",
            status: status,
            syncedAt: fixedNow
        )
    }

    private func makeModel(
        sources: [PIMSource],
        collections: [PIMSource.ID: [PIMCollection]] = [:],
        writer: RecordingWriter? = nil
    ) async throws -> (TasksEditingModel, RecordingWriter) {
        let sourceStore = SourceStore()
        for source in sources {
            try await sourceStore.save(source)
        }
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: CredentialStore(),
            localData: LocalDataStore(),
            now: { Self.fixedNow }
        )
        let collectionStore = CollectionStore()
        for (sourceID, list) in collections {
            try await collectionStore.saveCollections(list, for: sourceID)
        }
        let collectionService = PIMCollectionService(
            coordinator: coordinator,
            store: collectionStore,
            credentials: CredentialStore(),
            now: { Self.fixedNow }
        )
        let recording = writer ?? RecordingWriter()
        let model = TasksEditingModel(
            writeService: recording,
            coordinator: coordinator,
            collectionService: collectionService,
            now: { Self.fixedNow }
        )
        return (model, recording)
    }

    // MARK: - Target resolution

    @Test("load keeps writable lists and drops the rest")
    func loadFiltersTargets() async throws {
        let (model, _) = try await makeModel(
            sources: [
                Self.source(id: "dav"),
                Self.source(id: "g", provider: .google),
                Self.source(id: "ro", writable: false),
                Self.source(id: "card", provider: .cardDAV),
            ],
            collections: [
                "dav": [
                    Self.collection(
                        id: "list1",
                        sourceID: "dav",
                        isPrimary: true
                    ),
                    Self.collection(
                        id: "locked",
                        sourceID: "dav",
                        isReadOnly: true
                    ),
                ],
                "g": [Self.collection(id: "glist", sourceID: "g")],
                "ro": [Self.collection(id: "list2", sourceID: "ro")],
                "card": [Self.collection(id: "list3", sourceID: "card")],
            ]
        )

        await model.load()

        // Read-only, read-capability-only, and CardDAV-provider lists
        // never reach the picker.
        #expect(
            model.targets.map(\.id).sorted()
                == ["glist", "list1"]
        )
        #expect(model.defaultTarget?.id == "list1")
    }

    @Test("canEdit gates on source writability and collection access")
    func editability() async throws {
        let (model, _) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [
                    Self.collection(id: "list1", sourceID: "s1"),
                    Self.collection(
                        id: "locked",
                        sourceID: "s1",
                        isReadOnly: true
                    ),
                ],
            ]
        )
        await model.load()

        #expect(model.canEdit(Self.task(collectionID: "list1")))
        #expect(!model.canEdit(Self.task(collectionID: "locked")))
        #expect(!model.canEdit(Self.task(collectionID: "gone")))
    }

    // MARK: - Mutations

    @Test("create writes a new task into the chosen list")
    func createDispatches() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "list1", sourceID: "s1")],
            ]
        )
        await model.load()
        var draft = TaskDraft()
        draft.title = "Ship it"
        draft.targetID = "list1"

        let saved = try await model.create(draft)

        #expect(saved.title == "Ship it")
        guard case .create(let task, let collectionID) =
            writer.calls.first
        else {
            Issue.record("expected a single create call")
            return
        }
        #expect(collectionID == "list1")
        #expect(task.title == "Ship it")
        #expect(writer.calls.count == 1)
    }

    @Test("update replaces the writable fields in place")
    func updateDispatches() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "list1", sourceID: "s1")],
            ]
        )
        await model.load()
        var draft = TaskDraft(task: Self.task())
        draft.notes = "Remember the milk"

        _ = try await model.update(draft, for: Self.task())

        guard case .update(let task) = writer.calls.first else {
            Issue.record("expected a single update call")
            return
        }
        #expect(task.notes == "Remember the milk")
        #expect(writer.calls.count == 1)
    }

    @Test("a list change routes through the cross-collection move")
    func updateMoves() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [
                    Self.collection(id: "list1", sourceID: "s1"),
                    Self.collection(id: "list2", sourceID: "s1"),
                ],
            ]
        )
        await model.load()
        var draft = TaskDraft(task: Self.task())
        draft.targetID = "list2"

        _ = try await model.update(draft, for: Self.task())

        guard case .move(let task, let targetID) = writer.calls.first
        else {
            Issue.record("expected a single move call")
            return
        }
        #expect(targetID == "list2")
        #expect(task.uid == "uid-t1@brev")
        #expect(writer.calls.count == 1)
    }

    @Test("delete removes the task through the write seam")
    func deleteDispatches() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "list1", sourceID: "s1")],
            ]
        )
        await model.load()

        try await model.delete(Self.task())

        guard case .delete = writer.calls.first else {
            Issue.record("expected a single delete call")
            return
        }
        #expect(writer.calls.count == 1)
    }

    @Test("toggling completion stamps and clears completedAt")
    func toggleCompleted() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "list1", sourceID: "s1")],
            ]
        )
        await model.load()

        _ = try await model.toggleCompleted(Self.task())

        guard case .update(let done) = writer.calls.first else {
            Issue.record("expected an update call")
            return
        }
        #expect(done.status == .completed)
        #expect(done.completedAt == Self.fixedNow)

        _ = try await model.toggleCompleted(
            Self.task(status: .completed)
        )

        guard case .update(let reopened) = writer.calls.last else {
            Issue.record("expected a second update call")
            return
        }
        #expect(reopened.status == .needsAction)
        #expect(reopened.completedAt == nil)
    }

    @Test("undo restores the previous status and timestamp with the latest provider version")
    func undoCompletion() async throws {
        let (model, _) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [Self.collection(id: "list1", sourceID: "s1")]]
        )
        await model.load()
        for status in [PIMTaskStatus.inProcess, .completed, .cancelled] {
            var original = Self.task(status: status)
            original.completedAt = status == .completed ? Self.fixedNow.addingTimeInterval(-3600) : nil
            var current = try await model.toggleCompleted(original)
            current.providerVersion = "new"
            current.notes = "Keep this change"
            let restored = try await model.undoCompletion(of: current, restoring: original)
            #expect(restored.status == original.status)
            #expect(restored.completedAt == original.completedAt)
            #expect(restored.providerVersion == "new")
            #expect(restored.notes == "Keep this change")
        }
    }

    @Test("undo cannot apply a previous status to a different or read-only task")
    func undoRequiresWritableOriginal() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [
                Self.collection(id: "list1", sourceID: "s1"),
                Self.collection(id: "locked", sourceID: "s1", isReadOnly: true)
            ]]
        )
        await model.load()
        let readOnly = Self.task(collectionID: "locked")
        await #expect(throws: PIMTaskWriteService.WriteError.notWritable) {
            try await model.undoCompletion(of: readOnly, restoring: readOnly)
        }
        await #expect(throws: PIMTaskWriteService.WriteError.notWritable) {
            try await model.undoCompletion(of: Self.task(), restoring: Self.task(id: "other"))
        }
        #expect(writer.calls.isEmpty)
    }

    @Test("Task edits reject missing and foreign lists without updating the original")
    func taskEditsStayOnOriginalSource() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1"), Self.source(id: "s2", provider: .google)],
            collections: [
                "s1": [Self.collection(id: "list1", sourceID: "s1")],
                "s2": [Self.collection(id: "other", sourceID: "s2")],
            ]
        )
        await model.load()
        let task = Self.task()
        #expect(model.availableTargets(for: nil).count == 2)
        #expect(model.availableTargets(for: task).map(\.id) == ["list1"])
        for id: String? in ["other", "missing", nil] {
            var draft = TaskDraft(task: task)
            draft.targetID = id
            await #expect(throws: PIMTaskWriteService.WriteError.notWritable) {
                try await model.update(draft, for: task)
            }
        }
        let stale = Self.task(sourceID: "s2", collectionID: "list1")
        await #expect(throws: PIMTaskWriteService.WriteError.notWritable) {
            try await model.toggleCompleted(stale)
        }
        await #expect(throws: PIMTaskWriteService.WriteError.notWritable) {
            try await model.delete(stale)
        }
        #expect(writer.calls.isEmpty)
    }

    // MARK: - Errors

    @Test("create without a writable target surfaces notWritable")
    func createRequiresTarget() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "list1", sourceID: "s1")],
            ]
        )
        await model.load()
        var draft = TaskDraft()
        draft.title = "Nowhere"
        draft.targetID = "missing"

        await #expect(
            throws: PIMTaskWriteService.WriteError.notWritable
        ) {
            try await model.create(draft)
        }
        #expect(writer.calls.isEmpty)
        #expect(model.lastError != nil)
    }

    @Test("a model without a write service cannot author")
    func noWriteService() async throws {
        let sourceStore = SourceStore()
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: CredentialStore(),
            localData: LocalDataStore(),
            now: { Self.fixedNow }
        )
        let model = TasksEditingModel(
            writeService: nil,
            coordinator: coordinator,
            collectionService: nil,
            now: { Self.fixedNow }
        )

        #expect(!model.canAuthor)
        await model.load()
        #expect(model.targets.isEmpty)
    }

    @Test("offline queue counts, pending task badges, and conflict discard surface through TasksEditingModel")
    func offlineQueueStateSurfacing() async throws {
        let queue = PIMOfflineWriteQueue.inMemory(now: { Self.fixedNow })
        let writer = RecordingWriter()
        writer.offlineWriteQueue = queue
        let list = Self.collection(id: "list1", sourceID: "s1")
        let (model, _) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: ["s1": [list]],
            writer: writer
        )

        let pendingOp = PIMOfflineWriteOperation(
            sourceID: "s1",
            payload: .createTask(
                task: Self.task(id: "offline-t1", sourceID: "s1", collectionID: "list1"),
                collection: list
            ),
            localItemID: "offline-t1",
            itemTitle: "Offline Task",
            createdAt: Self.fixedNow
        )
        let conflictOp = PIMOfflineWriteOperation(
            sourceID: "s1",
            payload: .updateTask(
                task: Self.task(id: "conflict-t1", sourceID: "s1", collectionID: "list1"),
                collection: list
            ),
            localItemID: "conflict-t1",
            itemTitle: "Conflicted Task",
            createdAt: Self.fixedNow
        )
        try await queue.enqueue(pendingOp)
        try await queue.recordConflict(
            PIMOfflineWriteConflict(
                operation: conflictOp,
                reason: .preconditionFailed,
                message: "Task changed on server",
                detectedAt: Self.fixedNow
            )
        )

        await model.load()

        #expect(model.pendingWriteCount == 1)
        #expect(model.hasPendingWrites)
        #expect(model.isPendingSync("offline-t1"))
        #expect(!model.isPendingSync("other"))
        #expect(model.conflicts.count == 1)

        await model.discardConflict(model.conflicts[0], restoringWith: nil)
        #expect(model.conflicts.isEmpty)
        #expect(!model.hasConflicts)
    }

    @Test("editing a floating task's deadline clears dueIsDateOnly while title-only edits preserve floating status")
    func updateAppliesDraftResolvedDueIsDateOnly() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "list1", sourceID: "s1")],
            ]
        )
        await model.load()

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12UTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0)))
        var la = Calendar(identifier: .gregorian)
        la.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let dec12At1700PST = try #require(la.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 17)))

        let floatingICS = """
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VTODO
        UID:float-edit-1
        SUMMARY:Tax filing
        DUE;VALUE=DATE:20261212
        STATUS:NEEDS-ACTION
        END:VTODO
        END:VCALENDAR
        """
        let floatingTask = PIMTask(
            id: "list1|k-float",
            sourceID: "s1",
            collectionID: "list1",
            providerItemKey: "k-float",
            uid: "float-edit-1",
            title: "Tax filing",
            due: dec12UTC,
            dueIsDateOnly: true,
            status: .needsAction,
            rawPayload: floatingICS
        )

        // Changing deadline from floating Dec 12 to Dec 12 17:00 PST (= 2026-12-13 01:00 UTC) must clear dueIsDateOnly.
        var deadlineDraft = TaskDraft(task: floatingTask)
        deadlineDraft.due = dec12At1700PST
        _ = try await model.update(deadlineDraft, for: floatingTask)

        guard case .update(let timedUpdate) = writer.calls.first else {
            Issue.record("expected timed update call")
            return
        }
        #expect(timedUpdate.due == dec12At1700PST)
        #expect(timedUpdate.dueIsDateOnly == false)
        #expect(timedUpdate.isDueDateOnly == false)
        let timedICS = PIMTaskICSWriter.vcalendar(for: timedUpdate, dtstamp: Self.fixedNow)
        #expect(timedICS.contains("DUE:20261213T010000Z"))
        #expect(!timedICS.contains("DUE;VALUE=DATE:"))

        // Renaming a legacy floating task (dueIsDateOnly == false, rawPayload has VALUE=DATE) without editing due preserves
        // floating status.
        let legacyFloatingTask = PIMTask(
            id: "list1|k-legacy",
            sourceID: "s1",
            collectionID: "list1",
            providerItemKey: "k-legacy",
            uid: "float-edit-1",
            title: "Tax filing",
            due: dec12UTC,
            dueIsDateOnly: false,
            status: .needsAction,
            rawPayload: floatingICS
        )
        var renameDraft = TaskDraft(task: legacyFloatingTask)
        renameDraft.title = "Tax filing (final)"
        _ = try await model.update(renameDraft, for: legacyFloatingTask)

        guard writer.calls.count == 2, case .update(let renamedUpdate) = writer.calls[1] else {
            Issue.record("expected rename update call")
            return
        }
        #expect(renamedUpdate.due == dec12UTC)
        #expect(renamedUpdate.dueIsDateOnly == true)
        #expect(renamedUpdate.isDueDateOnly == true)
        let renamedICS = PIMTaskICSWriter.vcalendar(for: renamedUpdate, dtstamp: Self.fixedNow)
        #expect(renamedICS.contains("DUE;VALUE=DATE:20261212"))
    }

    private actor MemoryTaskStore: PIMTaskStore {
        var byCollection: [PIMCollection.ID: [PIMTask]] = [:]

        func tasks(for _: PIMSource.ID, collectionID: PIMCollection.ID) async throws -> [PIMTask] {
            byCollection[collectionID] ?? []
        }

        func tasks(for _: PIMSource.ID) async throws -> [PIMTask] {
            byCollection.values.flatMap { $0 }
        }

        func saveTasks(_ tasks: [PIMTask], for _: PIMSource.ID, collectionID: PIMCollection.ID) async throws {
            byCollection[collectionID] = tasks
        }

        func deleteTasks(for _: PIMSource.ID, collectionID: PIMCollection.ID) async throws {
            byCollection[collectionID] = nil
        }
    }

    @Test("Google insert via TasksEditingModel normalizes canonical midnight-UTC due and is not overdue at 15:00 Oslo")
    func googleInsertThroughEditingModelNotOverdueInOslo() async throws {
        let sourceStore = SourceStore()
        let collectionStore = CollectionStore()
        let taskStore = MemoryTaskStore()
        var source = Self.source(id: "g-src", provider: .google)
        source.linkedAccountID = "acct-google"
        let collection = Self.collection(id: "g-list", sourceID: "g-src")
        try await sourceStore.save(source)
        try await collectionStore.saveCollections([collection], for: source.id)

        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: CredentialStore(),
            localData: LocalDataStore(),
            now: { Self.fixedNow }
        )
        let collectionService = PIMCollectionService(
            coordinator: coordinator,
            store: collectionStore,
            credentials: CredentialStore(),
            now: { Self.fixedNow }
        )
        let googleWriter = GoogleTaskWriter { request in
            let body = Data(
                #"{"id":"g-oslo-1","etag":"\"v1\"","title":"File expense report","due":"2026-12-12T00:00:00.000Z","position":"0001"}"#
                    .utf8
            )
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (body, response)
        }
        let writeService = PIMTaskWriteService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            taskStore: taskStore,
            credentials: CredentialStore(),
            googleWriter: googleWriter,
            googleAccessToken: { _ in "token" },
            now: { Self.fixedNow }
        )
        let model = TasksEditingModel(
            writeService: writeService,
            coordinator: coordinator,
            collectionService: collectionService,
            now: { Self.fixedNow }
        )
        await model.load()

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12NoonUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 12)))
        let dec12MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0)))

        var draft = TaskDraft()
        draft.title = "File expense report"
        draft.due = dec12NoonUTC
        draft.targetID = collection.id

        let saved = try await model.create(draft)
        #expect(saved.due == dec12MidnightUTC)
        #expect(saved.dueIsDateOnly == true)

        var oslo = Calendar(identifier: .gregorian)
        oslo.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let oslo1500 = try #require(oslo.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 15, minute: 0)))
        let cachedTasks = try await taskStore.tasks(for: source.id, collectionID: collection.id)
        let briefing = ProactiveAssistantEngine.buildBriefing(
            inbox: [],
            calendarSnapshot: MailboxToolCalendarSnapshot(
                events: [],
                tasks: cachedTasks,
                calendarNamesByCollectionID: [:],
                taskListNamesByCollectionID: [collection.id: "Google Tasks"],
                userEmails: ["henrik@ogard.no"]
            ),
            memoryEntries: [],
            vipSenders: [],
            myAddresses: ["henrik@ogard.no"],
            now: oslo1500,
            calendar: oslo,
            classify: { _, _ in .primary }
        )
        #expect(briefing.schedule.dueTasks.count == 1)
        #expect(briefing.schedule.dueTasks.first?.id == saved.id)
        #expect(briefing.schedule.dueTasks.first?.dueIsDateOnly == true)
        #expect(briefing.schedule.dueTasks.first?.isOverdue == false)
    }

    @Test(
        "TaskDraft picker initializer maps floating due onto its local calendar day west of UTC while preserving untouched draft semantics"
    )
    func pickerDueDateMapsFloatingDayInLosAngeles() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0)))

        var la = Calendar(identifier: .gregorian)
        la.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))

        let floatingTask = PIMTask(
            id: "list1|float-la",
            sourceID: "s1",
            collectionID: "list1",
            providerItemKey: "float-la",
            title: "Submit report",
            due: dec12MidnightUTC,
            dueIsDateOnly: true,
            status: .needsAction
        )

        let initialPicker = TaskDraft.initialPickerDueDate(for: floatingTask, calendar: la)
        let pickerDay = la.dateComponents([.year, .month, .day, .hour, .minute], from: initialPicker)
        #expect(pickerDay.year == 2026)
        #expect(pickerDay.month == 12)
        #expect(pickerDay.day == 12)
        #expect(pickerDay.hour == 0)
        #expect(pickerDay.minute == 0)

        // Leaving picker untouched (or toggling due off then back on at initial picker value) keeps floating Dec 12.
        var untouchedDraft = TaskDraft(task: floatingTask)
        untouchedDraft.title = "Submit report (edited)"
        #expect(untouchedDraft.due == dec12MidnightUTC)
        #expect(untouchedDraft.resolvedDueIsDateOnly == true)

        untouchedDraft.setDueEnabled(false, pickerDate: initialPicker, initialPickerDate: initialPicker)
        #expect(untouchedDraft.due == nil)
        untouchedDraft.setDueEnabled(true, pickerDate: initialPicker, initialPickerDate: initialPicker)
        #expect(untouchedDraft.due == dec12MidnightUTC)
        #expect(untouchedDraft.resolvedDueIsDateOnly == true)

        // Changing only the hour on the picker to 17:00 saves Dec 12 at 17:00 PST (not Dec 11 at 17:00 PST).
        let changedHour = try #require(la.date(bySettingHour: 17, minute: 0, second: 0, of: initialPicker))
        let changedParts = la.dateComponents([.year, .month, .day, .hour], from: changedHour)
        #expect(changedParts.year == 2026)
        #expect(changedParts.month == 12)
        #expect(changedParts.day == 12)
        #expect(changedParts.hour == 17)

        var timedDraft = TaskDraft(task: floatingTask)
        timedDraft.due = changedHour
        #expect(timedDraft.resolvedDueIsDateOnly == false)

        // Timed tasks initialize the picker to their exact instant.
        let timedTask = PIMTask(
            id: "list1|timed-la",
            sourceID: "s1",
            collectionID: "list1",
            providerItemKey: "timed-la",
            title: "Call",
            due: changedHour,
            dueIsDateOnly: false,
            status: .needsAction
        )
        #expect(TaskDraft.initialPickerDueDate(for: timedTask, calendar: la) == changedHour)
    }

    @Test(
        "explicit picker edits matching the original UTC instant (01:00 Oslo and Dec 11 16:00 LA) serialize as timed, not VALUE=DATE"
    )
    func explicitPickerEditAtOriginalUTCInstantPreservesSelectedTime() async throws {
        let (model, writer) = try await makeModel(
            sources: [Self.source(id: "s1")],
            collections: [
                "s1": [Self.collection(id: "list1", sourceID: "s1")],
            ]
        )
        await model.load()

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0)))

        var oslo = Calendar(identifier: .gregorian)
        oslo.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let osloDec12_0100 = try #require(oslo.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 1)))
        #expect(osloDec12_0100 == dec12MidnightUTC)

        var la = Calendar(identifier: .gregorian)
        la.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let laDec11_1600 = try #require(la.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 16)))
        #expect(laDec11_1600 == dec12MidnightUTC)

        let floatingICS = """
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VTODO
        UID:utc-collision-1
        SUMMARY:Submit filing
        DUE;VALUE=DATE:20261212
        STATUS:NEEDS-ACTION
        END:VTODO
        END:VCALENDAR
        """
        let floatingTask = PIMTask(
            id: "list1|utc-collision-1",
            sourceID: "s1",
            collectionID: "list1",
            providerItemKey: "utc-collision-1",
            uid: "utc-collision-1",
            title: "Submit filing",
            due: dec12MidnightUTC,
            dueIsDateOnly: true,
            status: .needsAction,
            rawPayload: floatingICS
        )

        for (index, chosenInstant) in [osloDec12_0100, laDec11_1600].enumerated() {
            var draft = TaskDraft(task: floatingTask)
            draft.setDueFromPicker(chosenInstant)
            #expect(draft.resolvedDueIsDateOnly == false)

            _ = try await model.update(draft, for: floatingTask)
            guard writer.calls.count == index + 1, case .update(let saved) = writer.calls[index] else {
                Issue.record("expected update call \(index)")
                return
            }
            #expect(saved.due == chosenInstant)
            #expect(saved.dueIsDateOnly == false)
            #expect(saved.isDueDateOnly == false)

            let ics = PIMTaskICSWriter.vcalendar(for: saved, dtstamp: Self.fixedNow)
            #expect(ics.contains("DUE:20261212T000000Z"))
            #expect(!ics.contains("DUE;VALUE=DATE:"))

            // Surviving Codable round-trip (e.g. offline queue / JSON cache) must also keep timed status.
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let roundTripped = try decoder.decode(PIMTask.self, from: encoder.encode(saved))
            #expect(roundTripped.dueIsDateOnly == false)
            #expect(roundTripped.isDueDateOnly == false)
        }
    }
}
