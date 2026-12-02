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

#if os(macOS)
import AppKit
import BrevBackend
import BrevCalendar
@testable import BrevMail
import BrevSettings
import Foundation
import Testing

@Suite("MacSleepWakeCoordinator")
@MainActor
struct MacSleepWakeCoordinatorTests {
    @Test("willSleepNotification triggers sleep hook once and is idempotent if fired twice")
    func willSleepIsIdempotent() {
        let center = NotificationCenter()
        var sleepCount = 0
        var wakeCount = 0
        let coordinator = MacSleepWakeCoordinator(
            notificationCenter: center,
            wakeDebounceDuration: .milliseconds(20),
            onWillSleep: { sleepCount += 1 },
            onDidWake: { wakeCount += 1 }
        )
        coordinator.start()
        defer { coordinator.stop() }

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(coordinator.isSystemAsleep == true)
        #expect(sleepCount == 1)

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(coordinator.isSystemAsleep == true)
        #expect(sleepCount == 1)
        #expect(wakeCount == 0)
    }

    @Test("didWakeNotification clears asleep state and triggers wake hook after debounce")
    func didWakeTriggersReconnectHook() async {
        let center = NotificationCenter()
        var sleepCount = 0
        var wakeCount = 0
        let (wakeStream, wakeContinuation) = AsyncStream<Void>.makeStream()
        var wakes = wakeStream.makeAsyncIterator()

        let coordinator = MacSleepWakeCoordinator(
            notificationCenter: center,
            wakeDebounceDuration: .milliseconds(25),
            onWillSleep: { sleepCount += 1 },
            onDidWake: {
                wakeCount += 1
                wakeContinuation.yield()
            }
        )
        coordinator.start()
        defer { coordinator.stop() }

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(coordinator.isSystemAsleep == true)
        #expect(sleepCount == 1)

        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        _ = await wakes.next()

        #expect(coordinator.isSystemAsleep == false)
        #expect(wakeCount == 1)
    }

    @Test("rapid duplicate wake notifications coalesce into a single reconnect pass")
    func rapidDuplicateWakesCoalesce() async {
        let center = NotificationCenter()
        var wakeCount = 0
        let (wakeStream, wakeContinuation) = AsyncStream<Void>.makeStream()
        var wakes = wakeStream.makeAsyncIterator()

        let coordinator = MacSleepWakeCoordinator(
            notificationCenter: center,
            wakeDebounceDuration: .milliseconds(40),
            onWillSleep: {},
            onDidWake: {
                wakeCount += 1
                wakeContinuation.yield()
            }
        )
        coordinator.start()
        defer { coordinator.stop() }

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(10))
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(10))
        center.post(name: NSWorkspace.didWakeNotification, object: nil)

        _ = await wakes.next()
        try? await Task.sleep(for: .milliseconds(80))

        #expect(coordinator.isSystemAsleep == false)
        #expect(wakeCount == 1)
    }

    @Test("dark-wake burst followed by immediate sleep cancels pending wake without firing")
    func darkWakeCancelledBySleep() async {
        let center = NotificationCenter()
        var sleepCount = 0
        var wakeCount = 0

        let coordinator = MacSleepWakeCoordinator(
            notificationCenter: center,
            wakeDebounceDuration: .milliseconds(60),
            onWillSleep: { sleepCount += 1 },
            onDidWake: { wakeCount += 1 }
        )
        coordinator.start()
        defer { coordinator.stop() }

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(sleepCount == 1)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(15))
        center.post(name: NSWorkspace.willSleepNotification, object: nil)

        try? await Task.sleep(for: .milliseconds(100))

        #expect(coordinator.isSystemAsleep == true)
        #expect(sleepCount == 1)
        #expect(wakeCount == 0)
    }

    @Test("duplicate wake while reconnect pass is already active does not trigger a storm")
    func duplicateWakeDuringActivePassCoalesces() async {
        let center = NotificationCenter()
        var wakeCount = 0
        let (startedStream, startedContinuation) = AsyncStream<Void>.makeStream()
        var started = startedStream.makeAsyncIterator()
        let (releaseStream, releaseContinuation) = AsyncStream<Void>.makeStream()
        var release = releaseStream.makeAsyncIterator()

        let coordinator = MacSleepWakeCoordinator(
            notificationCenter: center,
            wakeDebounceDuration: .milliseconds(15),
            onWillSleep: {},
            onDidWake: {
                wakeCount += 1
                startedContinuation.yield()
                _ = await release.next()
            }
        )
        coordinator.start()
        defer { coordinator.stop() }

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        _ = await started.next()

        // Duplicate wake arrives while the first pass is still in flight.
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        releaseContinuation.yield()
        try? await Task.sleep(for: .milliseconds(50))

        #expect(wakeCount == 1)
    }

    @Test("stop removes observers and cancels pending wake without firing stale callbacks")
    func stopRemovesObserversAndCancelsPendingWake() async {
        let center = NotificationCenter()
        var sleepCount = 0
        var wakeCount = 0

        let coordinator = MacSleepWakeCoordinator(
            notificationCenter: center,
            wakeDebounceDuration: .milliseconds(50),
            onWillSleep: { sleepCount += 1 },
            onDidWake: { wakeCount += 1 }
        )
        coordinator.start()

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(sleepCount == 1)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)

        coordinator.stop()
        #expect(coordinator.isStarted == false)

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(90))

        #expect(sleepCount == 1)
        #expect(wakeCount == 0)
    }

    @Test("deallocation removes observers and cancels pending wake tasks")
    func deallocationRemovesObservers() async {
        let center = NotificationCenter()
        var sleepCount = 0
        var wakeCount = 0
        weak var weakCoordinator: MacSleepWakeCoordinator?

        do {
            let coordinator = MacSleepWakeCoordinator(
                notificationCenter: center,
                wakeDebounceDuration: .milliseconds(50),
                onWillSleep: { sleepCount += 1 },
                onDidWake: { wakeCount += 1 }
            )
            weakCoordinator = coordinator
            coordinator.start()
            center.post(name: NSWorkspace.willSleepNotification, object: nil)
            center.post(name: NSWorkspace.didWakeNotification, object: nil)
            #expect(sleepCount == 1)
        }

        #expect(weakCoordinator == nil)

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(90))

        #expect(sleepCount == 1)
        #expect(wakeCount == 0)
    }

    @Test("AppSession sleep/wake suspends schedulers, replays mail and PIM queues, and refreshes live backends")
    func appSessionSleepWakeReconnectsAndReplays() async throws {
        let workspaceCenter = NotificationCenter()
        let appCenter = NotificationCenter()
        let backend = SleepWakeSpyBackend(
            account: BrevAccount(
                id: "live-1",
                displayName: "Live",
                emailAddress: "live@example.test",
                backendIdentifier: BrevAccount.imapSMTPBackendIdentifier
            )
        )
        let pimSource = PIMSource(
            id: "pim-1",
            kind: .calendar,
            provider: .calDAV,
            displayName: "Work Calendar",
            syncEnabled: true,
            status: .ready
        )
        var syncedPIMSourceIDs: [String] = []
        let receivedWillSleep = AtomicCounter()
        let receivedDidWake = AtomicCounter()
        let sleepToken = appCenter.addObserver(forName: .brevSystemWillSleep, object: nil, queue: .main) { _ in
            receivedWillSleep.increment()
        }
        let wakeToken = appCenter.addObserver(forName: .brevSystemDidWake, object: nil, queue: .main) { _ in
            receivedDidWake.increment()
        }
        defer {
            appCenter.removeObserver(sleepToken)
            appCenter.removeObserver(wakeToken)
        }

        let session = AppSession(
            backend: backend,
            accountStore: InMemoryAccountStore(),
            tokenStore: SleepWakeTokenStore(),
            notificationCenter: appCenter
        )
        session.pimSyncScheduler.sourcesProvider = { [pimSource] }
        session.pimSyncScheduler.syncSource = { source in
            syncedPIMSourceIDs.append(source.id)
            return nil
        }
        session.pimSyncScheduler.start(interval: 300)
        session.backgroundMail.start(interval: 300)

        session.startSleepWakeLifecycle(
            notificationCenter: workspaceCenter,
            wakeDebounceDuration: .milliseconds(15)
        )
        defer {
            session.stopSleepWakeLifecycle()
            session.pimSyncScheduler.stop()
            session.backgroundMail.stop()
        }

        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(session.isSystemAsleep == true)
        #expect(receivedWillSleep.value == 1)
        #expect(session.backgroundMail.isActive == true)
        #expect(session.pimSyncScheduler.isActive == true)

        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)

        for _ in 0 ..< 40 {
            if receivedDidWake.value > 0, await backend.refreshCount > 0, !syncedPIMSourceIDs.isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }

        #expect(session.isSystemAsleep == false)
        #expect(receivedDidWake.value == 1)
        #expect(await backend.replayCount >= 1)
        #expect(await backend.refreshCount >= 1)
        #expect(syncedPIMSourceIDs == ["pim-1"])
    }

    @Test("sleep during active wake replay stops refresh, PIM sync, and background indexing")
    func sleepDuringActiveWakeReplayStopsFollowUpWork() async throws {
        let workspaceCenter = NotificationCenter()
        let appCenter = NotificationCenter()
        let suite = "MacSleepWakeCoordinatorTests-replay-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let (replayEntered, replayEnteredContinuation) = AsyncStream<Void>.makeStream()
        var replayEnteredIterator = replayEntered.makeAsyncIterator()
        let replayGate = AsyncGate()

        let backend = SleepWakeSpyBackend(
            account: BrevAccount(
                id: "live-cancel-replay",
                displayName: "Live",
                emailAddress: "live@example.test",
                backendIdentifier: BrevAccount.imapSMTPBackendIdentifier
            ),
            onReplay: {
                replayEnteredContinuation.yield()
                await replayGate.wait()
            }
        )

        let indexingEnvCalls = AtomicCounter()
        let indexing = BackgroundRecentIndexingCoordinator(
            settingsProvider: {
                BackgroundIndexingSettings(
                    isEnabled: true,
                    windowDays: .days30,
                    indexAttachments: false,
                    requireUnmeteredNetworkAndPower: true
                )
            },
            environmentProvider: {
                indexingEnvCalls.increment()
                return BackgroundIndexingEnvironmentSnapshot()
            },
            progressStore: BackgroundIndexingProgressStore(defaults: defaults),
            pacingDelay: .zero
        )

        let pimSource = PIMSource(
            id: "pim-cancel-1",
            kind: .calendar,
            provider: .calDAV,
            displayName: "Work Calendar",
            syncEnabled: true,
            status: .ready
        )
        var syncedPIMSourceIDs: [String] = []
        let session = AppSession(
            backend: backend,
            accountStore: InMemoryAccountStore(),
            tokenStore: SleepWakeTokenStore(),
            notificationCenter: appCenter,
            backgroundIndexing: indexing
        )
        session.pimSyncScheduler.sourcesProvider = { [pimSource] }
        session.pimSyncScheduler.syncSource = { source in
            syncedPIMSourceIDs.append(source.id)
            return nil
        }
        session.pimSyncScheduler.start(interval: 300)
        session.backgroundMail.start(interval: 300)
        session.startSleepWakeLifecycle(
            notificationCenter: workspaceCenter,
            wakeDebounceDuration: .milliseconds(10)
        )
        defer {
            Task { await replayGate.release() }
            session.stopSleepWakeLifecycle()
            session.pimSyncScheduler.stop()
            session.backgroundMail.stop()
            session.backgroundIndexing.stop()
        }

        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        _ = await replayEnteredIterator.next()

        // Sleep again before the wake replay finishes.
        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(session.isSystemAsleep == true)

        await replayGate.release()
        try? await Task.sleep(for: .milliseconds(60))

        #expect(session.isSystemAsleep == true)
        #expect(await backend.refreshCount == 0)
        #expect(syncedPIMSourceIDs.isEmpty)
        #expect(indexingEnvCalls.value == 0)
        #expect(session.backgroundIndexing.state == .idle)
    }

    @Test("sleep during in-flight wake refresh stops onRefreshCompleted and trailing reconcile from restarting indexing")
    func sleepDuringWakeRefreshStopsTrailingReconcile() async throws {
        let workspaceCenter = NotificationCenter()
        let appCenter = NotificationCenter()
        let suite = "MacSleepWakeCoordinatorTests-refresh-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let (refreshEntered, refreshEnteredContinuation) = AsyncStream<Void>.makeStream()
        var refreshEnteredIterator = refreshEntered.makeAsyncIterator()
        let refreshGate = AsyncGate()

        let backend = SleepWakeSpyBackend(
            account: BrevAccount(
                id: "live-cancel-refresh",
                displayName: "Live",
                emailAddress: "live@example.test",
                backendIdentifier: BrevAccount.imapSMTPBackendIdentifier
            ),
            onRefresh: {
                refreshEnteredContinuation.yield()
                await refreshGate.wait()
            }
        )

        let indexingEnvCalls = AtomicCounter()
        let indexing = BackgroundRecentIndexingCoordinator(
            settingsProvider: {
                BackgroundIndexingSettings(
                    isEnabled: true,
                    windowDays: .days30,
                    indexAttachments: false,
                    requireUnmeteredNetworkAndPower: true
                )
            },
            environmentProvider: {
                indexingEnvCalls.increment()
                return BackgroundIndexingEnvironmentSnapshot()
            },
            progressStore: BackgroundIndexingProgressStore(defaults: defaults),
            pacingDelay: .zero
        )

        let pimSource = PIMSource(
            id: "pim-cancel-2",
            kind: .calendar,
            provider: .calDAV,
            displayName: "Work Calendar",
            syncEnabled: true,
            status: .ready
        )
        var syncedPIMSourceIDs: [String] = []
        let session = AppSession(
            backend: backend,
            accountStore: InMemoryAccountStore(),
            tokenStore: SleepWakeTokenStore(),
            notificationCenter: appCenter,
            backgroundIndexing: indexing
        )
        session.pimSyncScheduler.sourcesProvider = { [pimSource] }
        session.pimSyncScheduler.syncSource = { source in
            syncedPIMSourceIDs.append(source.id)
            return nil
        }
        session.pimSyncScheduler.start(interval: 300)
        session.backgroundMail.start(interval: 300)
        session.startSleepWakeLifecycle(
            notificationCenter: workspaceCenter,
            wakeDebounceDuration: .milliseconds(10)
        )
        defer {
            Task { await refreshGate.release() }
            session.stopSleepWakeLifecycle()
            session.pimSyncScheduler.stop()
            session.backgroundMail.stop()
            session.backgroundIndexing.stop()
        }

        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        _ = await refreshEnteredIterator.next()

        // Sleep while the wake mail refresh is already awaiting the backend.
        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(session.isSystemAsleep == true)

        await refreshGate.release()
        try? await Task.sleep(for: .milliseconds(60))

        #expect(session.isSystemAsleep == true)
        #expect(syncedPIMSourceIDs.isEmpty)
        #expect(indexingEnvCalls.value == 0)
        #expect(session.backgroundIndexing.state == .idle)
    }

    @Test("AppSession sleep/wake skips demo-only sessions")
    func appSessionSleepWakeSkipsDemoSessions() async {
        let workspaceCenter = NotificationCenter()
        let appCenter = NotificationCenter()
        let demoBackend = SleepWakeSpyBackend(
            account: BrevAccount(
                id: "demo-1",
                displayName: "Demo",
                emailAddress: "demo@example.test",
                backendIdentifier: BrevAccount.demoBackendIdentifier
            )
        )
        let receivedNotifications = AtomicCounter()
        let sleepToken = appCenter.addObserver(forName: .brevSystemWillSleep, object: nil, queue: .main) { _ in
            receivedNotifications.increment()
        }
        let wakeToken = appCenter.addObserver(forName: .brevSystemDidWake, object: nil, queue: .main) { _ in
            receivedNotifications.increment()
        }
        defer {
            appCenter.removeObserver(sleepToken)
            appCenter.removeObserver(wakeToken)
        }

        let session = AppSession(
            backend: demoBackend,
            accountStore: InMemoryAccountStore(),
            tokenStore: SleepWakeTokenStore(),
            notificationCenter: appCenter
        )
        session.startSleepWakeLifecycle(
            notificationCenter: workspaceCenter,
            wakeDebounceDuration: .milliseconds(15)
        )
        defer { session.stopSleepWakeLifecycle() }

        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(60))

        #expect(session.isSystemAsleep == false)
        #expect(receivedNotifications.value == 0)
        #expect(await demoBackend.replayCount == 0)
        #expect(await demoBackend.refreshCount == 0)
    }

    @Test("BackgroundMailCoordinator and PIMSyncScheduler suspend ticks during sleep and resume after wake")
    func schedulersSuspendAndResumeAroundSleep() async {
        let (mailTicks, mailTicksContinuation) = AsyncStream<Void>.makeStream()
        let (mailResumedTicks, mailResumedContinuation) = AsyncStream<Void>.makeStream()
        let mailTickCalls = AtomicCounter()
        let mailRefreshes = AtomicCounter()
        let (mailDone, mailDoneContinuation) = AsyncStream<Void>.makeStream()
        var mailDoneIterator = mailDone.makeAsyncIterator()

        let mailCoordinator = BackgroundMailCoordinator(
            refresh: { _ in
                mailRefreshes.increment()
                mailDoneContinuation.yield()
                return nil
            },
            tickSource: { _ in
                mailTickCalls.increment() == 1 ? mailTicks : mailResumedTicks
            }
        )
        mailCoordinator.start(interval: 60)
        mailCoordinator.suspendForSleep()
        #expect(mailCoordinator.isActive == true)
        mailTicksContinuation.yield()
        try? await Task.sleep(for: .milliseconds(25))
        #expect(mailRefreshes.value == 0)

        mailCoordinator.resumeAfterWake()
        mailResumedContinuation.yield()
        _ = await mailDoneIterator.next()
        #expect(mailRefreshes.value == 1)
        mailCoordinator.stop()

        let (pimTicks, pimTicksContinuation) = AsyncStream<Void>.makeStream()
        let (pimResumedTicks, pimResumedContinuation) = AsyncStream<Void>.makeStream()
        let pimTickCalls = AtomicCounter()
        let pimSyncs = AtomicCounter()
        let (pimDone, pimDoneContinuation) = AsyncStream<Void>.makeStream()
        var pimDoneIterator = pimDone.makeAsyncIterator()

        let source = PIMSource(
            id: "cal-1",
            kind: .calendar,
            provider: .calDAV,
            displayName: "Calendar",
            syncEnabled: true,
            status: .ready
        )
        let pimScheduler = PIMSyncScheduler(
            sourcesProvider: { [source] },
            tickSource: { _ in
                pimTickCalls.increment() == 1 ? pimTicks : pimResumedTicks
            }
        )
        pimScheduler.syncSource = { _ in
            pimSyncs.increment()
            pimDoneContinuation.yield()
            return nil
        }
        pimScheduler.start(interval: 60)
        pimScheduler.suspendForSleep()
        #expect(pimScheduler.isActive == true)
        pimTicksContinuation.yield()
        try? await Task.sleep(for: .milliseconds(25))
        #expect(pimSyncs.value == 0)

        pimScheduler.resumeAfterWake()
        pimResumedContinuation.yield()
        _ = await pimDoneIterator.next()
        #expect(pimSyncs.value == 1)
        pimScheduler.stop()
    }
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.withLock { storage }
    }

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            storage += 1
            return storage
        }
    }
}

private actor AsyncGate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !released else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        released = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}

private final class SleepWakeSpyBackend: MailBackend, MailboxBackgroundRefreshing, @unchecked Sendable {
    let account: BrevAccount
    let capabilities: BackendCapabilities = .full
    private let state = SleepWakeSpyState()
    private let onReplay: (@Sendable () async -> Void)?
    private let onRefresh: (@Sendable () async -> Void)?

    var replayCount: Int {
        get async { await state.replayCount }
    }

    var refreshCount: Int {
        get async { await state.refreshCount }
    }

    init(
        account: BrevAccount,
        onReplay: (@Sendable () async -> Void)? = nil,
        onRefresh: (@Sendable () async -> Void)? = nil
    ) {
        self.account = account
        self.onReplay = onReplay
        self.onRefresh = onRefresh
    }

    func connect() async throws {}
    func disconnect() async {}
    func replayOfflineMutations() async {
        await state.incrementReplay()
        await onReplay?()
    }

    func folders() async throws -> [Folder] {
        [Folder(id: "INBOX", name: "Inbox", role: .inbox)]
    }

    func messages(in _: Folder, pageToken _: String?) async throws -> (
        headers: [MessageHeader],
        nextPageToken: String?
    ) {
        ([], nil)
    }

    func refresh(folder _: Folder) async throws {
        await state.incrementRefresh()
        await onRefresh?()
    }

    func refreshMailbox(for _: MailSourceID) async throws {
        await state.incrementRefresh()
        await onRefresh?()
    }

    func body(for messageID: MessageHeader.ID) async throws -> MessageBody {
        MessageBody(messageID: messageID)
    }

    func attachmentData(messageID _: MessageHeader.ID, attachmentID _: String) async throws -> Data {
        Data()
    }

    func setRead(_: Bool, for _: [MessageHeader.ID]) async throws {}
    func setFlagged(_: Bool, for _: [MessageHeader.ID]) async throws {}
    func move(messageIDs _: [MessageHeader.ID], to _: Folder) async throws {}
    func delete(messageIDs _: [MessageHeader.ID]) async throws {}
    func save(draft: Draft) async throws -> Draft { draft }
    func discard(draftID _: Draft.ID) async throws {}
    func send(draft _: Draft) async throws -> SendResult { SendResult(sentMessageID: "sent") }
    func search(_: SearchQuery) async throws -> [MessageHeader] { [] }
    func calendarEvent(from attachmentID: String) async throws -> CalendarEvent {
        CalendarEvent(
            id: attachmentID,
            title: "Event",
            start: Date(),
            end: Date(),
            location: nil,
            organizer: nil,
            attendees: [],
            description: nil
        )
    }

    func replyToCalendarInvite(messageID _: String, response _: AttendeeState) async throws {}
    func subscribeToChanges() -> AsyncStream<MailEvent> { AsyncStream { $0.finish() } }

    func extensionService<Service>(_ type: Service.Type) -> Service? {
        if ObjectIdentifier(type) == ObjectIdentifier(MailboxBackgroundRefreshing.self) {
            return self as? Service
        }
        return nil
    }
}

private actor SleepWakeTokenStore: TokenStore {
    private var tokens: [String: Token] = [:]

    func token(for accountID: String) -> Token? {
        tokens[accountID]
    }

    func setToken(_ token: Token, for accountID: String) {
        tokens[accountID] = token
    }

    func clearToken(for accountID: String) {
        tokens[accountID] = nil
    }
}

private actor SleepWakeSpyState {
    private(set) var replayCount = 0
    private(set) var refreshCount = 0

    func incrementReplay() {
        replayCount += 1
    }

    func incrementRefresh() {
        refreshCount += 1
    }
}
#endif
