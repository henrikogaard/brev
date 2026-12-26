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
import BrevCalendar
@testable import BrevMail
import BrevSettings
import Foundation
import Testing

@Suite("BackgroundMailCoordinator")
@MainActor
struct BackgroundMailCoordinatorTests {
    private static let account = BrevAccount(
        id: "bg-account",
        displayName: "Test",
        emailAddress: "test@example.org"
    )

    /// A tick source the test drives by hand plus a signal the refresh
    /// closure yields into, so assertions await real work instead of
    /// sleeping for wall-clock ticks.
    private struct DrivenTicks {
        let continuation: AsyncStream<Void>.Continuation
        let stream: AsyncStream<Void>
        let refreshContinuation: AsyncStream<Void>.Continuation
        var refreshes: AsyncStream<Void>.Iterator

        init() {
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            let (refreshes, refreshContinuation) = AsyncStream<Void>.makeStream()
            self.stream = stream
            self.continuation = continuation
            self.refreshContinuation = refreshContinuation
            self.refreshes = refreshes.makeAsyncIterator()
        }

        /// Lets one tick through and suspends until its refresh ran.
        mutating func tick() async {
            continuation.yield()
            _ = await refreshes.next()
        }
    }

    private func makeCoordinator(
        refresh: @escaping @Sendable ([any MailBackend]) async -> String?
    ) -> BackgroundMailCoordinator {
        BackgroundMailCoordinator(
            backendsProvider: { [MockBackend(account: Self.account)] },
            refresh: refresh
        )
    }

    private func makeCoordinator(
        ticks: DrivenTicks,
        refresh: @escaping @Sendable ([any MailBackend]) async -> String?
    ) -> BackgroundMailCoordinator {
        BackgroundMailCoordinator(
            backendsProvider: { [MockBackend(account: Self.account)] },
            refresh: refresh,
            tickSource: { _ in ticks.stream }
        )
    }

    #if os(macOS)
    private func inbox(_ accountID: String, unread: Int) -> MailSourceSection {
        let address = "\(accountID)@example.org"
        return MailSourceSection(
            id: MailSourceID(accountID: accountID, mailboxID: "box"),
            account: BrevAccount(id: accountID, displayName: "Alex", emailAddress: address),
            mailbox: Mailbox(id: "box", email: address, displayName: "Alex"),
            folders: [Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: unread)]
        )
    }

    @Test("Background badge updates respect visible accounts and selected badge sources")
    func menuBadges() {
        let coordinator = BackgroundMailCoordinator()
        var settings = NotificationSettings.defaults
        settings.badgePolicy = .selectedSources
        settings.setAccountOverride(accountID: "quiet", notificationsEnabled: true, badgeEnabled: false, soundEnabled: false)
        let sections = [inbox("work", unread: 4), inbox("quiet", unread: 5)]
        coordinator.menu.update(sections: sections, settings: settings, allowsCalendar: false)
        #expect(coordinator.menuUnreadCount == 4)
        #expect(coordinator.menu.inboxes.map(\.address) == ["work@example.org", "quiet@example.org"])
        coordinator.menu.refreshCounts(from: [inbox("hidden", unread: 6), inbox("work", unread: 7)], settings: settings)
        #expect(coordinator.menuUnreadCount == 7)
        #expect(coordinator.menu.inboxes.map(\.unread) == [7, nil])
        settings.badgeEnabled = false
        coordinator.menu.update(sections: sections, settings: settings, allowsCalendar: false)
        #expect(!coordinator.menu.showsCounts)
        #expect(coordinator.menuUnreadCount == 0)
        #expect(coordinator.menu.inboxes.count == 2)
    }

    @Test("Menu routing waits for a window, targets the exact source once and never falls back to another inbox")
    func menuRoute() {
        let coordinator = BackgroundMailCoordinator()
        let work = inbox("work", unread: 2)
        let home = inbox("home", unread: 3)
        coordinator.menu.update(sections: [work, home], settings: .defaults, allowsCalendar: false)
        coordinator.requestInbox(home.id)
        #expect(coordinator.menu.takeTarget(in: []) == nil)
        #expect(coordinator.menu.takeTarget(in: [work, home]) == SourceFolderID(sourceID: home.id, folderID: "inbox"))
        #expect(coordinator.menu.takeTarget(in: [work, home]) == nil)
        coordinator.requestInbox(home.id)
        #expect(coordinator.menu.takeTarget(in: [work]) == nil)
        #expect(coordinator.menu.takeTarget(in: [work, home]) == nil)
        coordinator.requestNewMessage()
        #expect(coordinator.menu.pendingRequest == .newMessage)
        coordinator.requestInbox(work.id)
        coordinator.menu.removeAccount(work.id.accountID)
        #expect(coordinator.menu.pendingRequest == nil)
        #expect(coordinator.menu.inboxes.map(\.id) == [home.id])
    }

    @Test("New Message From uses the chosen inbox without changing the selected account or displacing an open draft")
    func composeFromInbox() throws {
        let coordinator = BackgroundMailCoordinator()
        let home = inbox("home", unread: 0)
        let work = inbox("work", unread: 2)
        coordinator.menu.update(sections: [home, work], settings: .defaults, allowsCalendar: false)
        coordinator.requestNewMessage(from: work.id)
        #expect(coordinator.menu.pendingRequest == .composeFrom(work.id))
        let target = try #require(coordinator.menu.takeTarget(in: [home, work]))
        let navigation = MailNavigationState()
        navigation.selectFolder("inbox", in: home.id)
        navigation.presentNewMessage(prefill: ComposePrefill(), sourceID: target.sourceID)
        #expect(navigation.selectedSourceID == home.id)
        #expect(navigation.composeSourceID == work.id)
        let originalID = navigation.composePresentationID
        navigation.presentNewMessage(prefill: ComposePrefill(), sourceID: home.id)
        #expect(navigation.composePresentationID == originalID)
        #expect(navigation.composeSourceID == work.id)
        coordinator.requestNewMessage(from: work.id)
        #expect(coordinator.menu.takeTarget(in: [home]) == nil)
        coordinator.requestNewMessage(from: work.id)
        coordinator.menu.removeAccount(work.id.accountID)
        #expect(coordinator.menu.pendingRequest == nil)
        coordinator.requestNewMessage(from: work.id)
        #expect(coordinator.menu.pendingRequest == nil)
    }

    @Test("Show later appointments and turn a call into Join only inside its window")
    func upcomingMeetings() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let dayEnd = now.addingTimeInterval(3600)
        let call = PIMEvent(id: "call", sourceID: "s", collectionID: "c", providerItemKey: "key",
                            start: now.addingTimeInterval(600), end: now.addingTimeInterval(900),
                            conferenceURL: "https://meet.google.com/abc-defg-hij")
        func appointment(_ id: String) -> PIMEvent {
            PIMEvent(id: id, sourceID: "s", collectionID: "c", providerItemKey: id, summary: "Lunch",
                     start: now.addingTimeInterval(1200), end: now.addingTimeInterval(1800))
        }
        let lunch = appointment("lunch")
        var cancelled = appointment("cancelled")
        cancelled.status = .cancelled
        var declined = appointment("declined")
        declined.attendees = [.init(email: "me@example.test", rsvp: .declined)]
        let snapshot = MailboxToolCalendarSnapshot(events: [call, lunch, cancelled, declined], userEmails: ["me@example.test"])
        let rows = await BackgroundMailMeeting.project(snapshot, in: DateInterval(start: now, end: dayEnd))
        let upcoming = BackgroundMailMeeting.visible(rows, at: now, dayEnd: dayEnd)
        #expect(upcoming.map(\.id) == ["call", "lunch"])
        #expect(upcoming.allSatisfy { $0.join == nil })
        let soon = BackgroundMailMeeting.visible(rows, at: now.addingTimeInterval(300), dayEnd: dayEnd)
        #expect(soon.first?.join?.host == "meet.google.com")
        let ended = BackgroundMailMeeting.visible(rows, at: now.addingTimeInterval(900), dayEnd: dayEnd)
        #expect(ended.map(\.title) == ["Lunch"])
    }

    @Test("Only the unrestricted profile can show meetings, and stopping clears them")
    func menuCalendar() async throws {
        let coordinator = BackgroundMailCoordinator()
        let now = Date()
        let call = PIMEvent(id: "event", sourceID: "s", collectionID: "c", providerItemKey: "key",
                            start: now.addingTimeInterval(-60), end: now.addingTimeInterval(3600),
                            conferenceURL: "https://meet.google.com/abc-defg-hij")
        coordinator.menu.calendarProvider = { MailboxToolCalendarSnapshot(events: [call]) }
        coordinator.start(interval: nil)
        defer { coordinator.stop() }
        let sections = [inbox("work", unread: 0)]
        coordinator.menu.update(sections: sections, settings: .defaults, allowsCalendar: true)
        for _ in 0 ..< 100 where coordinator.menu.meetings.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.menu.meetings.first?.join?.host == "meet.google.com")
        coordinator.menu.update(sections: sections, settings: .defaults, allowsCalendar: false)
        #expect(coordinator.menu.meetings.isEmpty)
        coordinator.menu.update(sections: sections, settings: .defaults, allowsCalendar: true)
        coordinator.stop()
        await Task.yield()
        #expect(coordinator.menu.meetings.isEmpty)
    }
    #endif

    @Test("ticks drive repeated refreshes and record success")
    func ticksDriveRefreshes() async {
        let counter = RefreshCounter()
        var ticks = DrivenTicks()
        let signal = ticks.refreshContinuation
        let coordinator = makeCoordinator(ticks: ticks) { _ in
            await counter.bump()
            signal.yield()
            return nil
        }
        coordinator.start(interval: 60)
        await ticks.tick()
        await ticks.tick()
        coordinator.stop()

        #expect(await counter.value == 2)
        #expect(coordinator.lastSuccessfulRefresh != nil)
        #expect(coordinator.lastFailureSummary == nil)
        #expect(!coordinator.isManualSchedule)
    }

    @Test("failure summaries propagate to status")
    func failureSummaryPropagates() async {
        let coordinator = makeCoordinator { _ in "connection lost" }
        await coordinator.refreshNow()

        #expect(coordinator.lastFailureSummary == "connection lost")
        #expect(coordinator.lastSuccessfulRefresh == nil)
    }

    @Test("consecutive failures gate scheduled ticks until the backoff window elapses")
    func consecutiveFailuresGateTicks() async {
        let counter = RefreshCounter()
        var ticks = DrivenTicks()
        let signal = ticks.refreshContinuation
        let failures = Flag()
        let clock = MutableDate()
        let coordinator = BackgroundMailCoordinator(
            backendsProvider: { [MockBackend(account: Self.account)] },
            refresh: { _ in
                await counter.bump()
                signal.yield()
                return failures.value ? "still failing" : nil
            },
            tickSource: { _ in ticks.stream },
            now: { clock.value }
        )
        failures.value = true
        coordinator.start(interval: 60)
        await ticks.tick()
        // The first failure keeps the base interval, so the next tick 60 s
        // later still refreshes; that second consecutive failure stretches
        // the effective interval to 60 + 30 s.
        clock.value += 60
        await ticks.tick()

        // A tick inside the backoff window must be skipped.
        clock.value += 30
        ticks.continuation.yield()
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        #expect(await counter.value == 2)

        // Once the backoff window has elapsed the next tick refreshes.
        clock.value += 60
        await ticks.tick()
        #expect(await counter.value == 3)

        // A success resets the schedule back to the base interval.
        failures.value = false
        clock.value += 120
        await ticks.tick()
        #expect(await counter.value == 4)
        coordinator.stop()
    }

    @Test("stop halts further ticks")
    func stopHaltsTicks() async {
        let counter = RefreshCounter()
        var ticks = DrivenTicks()
        let signal = ticks.refreshContinuation
        let coordinator = makeCoordinator(ticks: ticks) { _ in
            await counter.bump()
            signal.yield()
            return nil
        }
        coordinator.start(interval: 60)
        await ticks.tick()
        coordinator.stop()
        // A tick yielded after stop must be dropped: the cancelled loop
        // checks Task.isCancelled before refreshing.
        ticks.continuation.yield()
        for _ in 0 ..< 10 {
            await Task.yield()
        }

        #expect(await counter.value == 1)
        #expect(!coordinator.isActive)
    }

    @Test("manual schedule activates without ticking")
    func manualScheduleSkipsTicks() async {
        let counter = RefreshCounter()
        let tickSourceRequested = Flag()
        let coordinator = BackgroundMailCoordinator(
            backendsProvider: { [MockBackend(account: Self.account)] },
            refresh: { _ in
                await counter.bump()
                return nil
            },
            tickSource: { _ in
                tickSourceRequested.value = true
                return AsyncStream<Void>.makeStream().stream
            }
        )
        coordinator.start(interval: nil)

        #expect(coordinator.isActive)
        #expect(coordinator.isManualSchedule)
        #expect(!tickSourceRequested.value)
        #expect(await counter.value == 0)
        coordinator.stop()
    }

    @Test("restart with same interval is a no-op")
    func sameIntervalRestartIsNoOp() {
        let coordinator = makeCoordinator { _ in nil }
        coordinator.start(interval: 60)
        #expect(coordinator.isActive)
        coordinator.start(interval: 60)
        #expect(coordinator.isActive)
        coordinator.stop()
    }

    @Test("root view keeps ticks unless background mail is on")
    func ownershipPolicy() {
        #expect(BackgroundMailOwnershipPolicy.rootViewOwnsTicks(backgroundMailEnabled: false))
        #expect(!BackgroundMailOwnershipPolicy.rootViewOwnsTicks(backgroundMailEnabled: true))
    }
}

private actor RefreshCounter {
    private(set) var value = 0
    func bump() { value += 1 }
}

/// Mutable box for observing a `@Sendable` tick-source closure.
private final class Flag: @unchecked Sendable {
    var value = false
}

/// Mutable clock for the coordinator's injectable `now` seam.
private final class MutableDate: @unchecked Sendable {
    var value = Date()
}
