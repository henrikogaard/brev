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
@testable import BrevMail
import BrevSettings
import Foundation
import Testing

@Suite("NewMailNotificationCoordinator")
@MainActor
struct NewMailNotificationCoordinatorTests {
    @Test("an older-dated higher IMAP UID is delivered while read alerts are dismissed by scoped ID")
    func delayedUIDArrivalAndScopedDismissal() async {
        func mail(_ uid: Int, date: Double) -> MessageHeader {
            MessageHeader(id: "INBOX:\(uid)", threadID: "thread", folderID: "INBOX", from: Correspondent(email: "s@example.org"),
                          subject: "Test", snippet: "", date: Date(timeIntervalSince1970: date), isRead: false)
        }
        let old = mail(42, date: 1_760_000_000)
        let incoming = mail(43, date: 1_750_000_000)
        let backend = BoundedHeaderTrackingBackend(account: .preview, headersByFolderID: ["INBOX": [old]])
        let account = backend.account.id
        var posted: [String] = [], dismissed: [String] = []
        let coordinator = NewMailNotificationCoordinator(notificationSettingsProvider: { .defaults }, refreshBackends: { _ in
            backend.markRead(old.id, in: "INBOX")
            backend.insert(incoming)
            return nil
        }, postNotification: { posted.append($0.messageID) }, dismissNotifications: { _, ids in dismissed += ids },
        deliveredRoutes: {
            [NotificationMailRoute(accountID: account, folderID: "INBOX", messageID: old.id),
             NotificationMailRoute(
                 accountID: account,
                 folderID: "INBOX",
                 messageID: "other-alert",
                 sourceID: MailSourceID(accountID: account, mailboxID: "other")
             )]
        }, applyBadgeCount: { _ in })
        _ = await coordinator.performBackgroundRefreshWithNotifications(backends: [backend])
        #expect(posted == [incoming.id])
        #expect(dismissed == [old.id])
        #expect(backend.unboundedCallCount == 0)
    }

    @Test("badge bursts reuse unaffected accounts and invalidate mailbox and connection changes", .timeLimit(.minutes(1)))
    func coalescesBadgeLifecycleChanges() async {
        let first = BoundedHeaderTrackingBackend(account: .preview, headersByFolderID: ["INBOX": []])
        let second = BoundedHeaderTrackingBackend(
            account: BrevAccount(id: "two", displayName: "Two", emailAddress: "two@example.org"),
            headersByFolderID: ["INBOX": []]
        )
        let (updates, signal) = AsyncStream<Int>.makeStream()
        var iterator = updates.makeAsyncIterator()
        let coordinator = NewMailNotificationCoordinator(
            notificationSettingsProvider: { .defaults },
            applyBadgeCount: { signal.yield($0) }
        )
        await coordinator.refreshUnreadBadge(backends: [first, second])
        _ = await iterator.next()
        for event in [
            MailEvent.mailboxChanged(mailboxID: "primary"),
            .accountConnected(accountID: first.account.id),
            .folderRefreshed(folderID: "INBOX")
        ] {
            await coordinator.handleBackendEvent(event, from: first, allBackends: [first, second])
        }
        _ = await iterator.next()
        #expect(first.folderReadCount == 2)
        #expect(second.folderReadCount == 1)
        await coordinator.handleBackendEvent(
            .accountDisconnected(accountID: first.account.id),
            from: first,
            allBackends: [second]
        )
        _ = await iterator.next()
        #expect(first.folderReadCount == 2)
        #expect(second.folderReadCount == 1)
        await coordinator.handleBackendEvent(
            .accountConnected(accountID: first.account.id),
            from: first,
            allBackends: [first, second]
        )
        _ = await iterator.next()
        #expect(first.folderReadCount == 3)
        signal.finish()
    }

    @Test("bounded notification refresh excludes the prior Unix timestamp and tolerates default mailbox lookup failure",
          arguments: [false, true])
    func boundedNotificationWatermark(failingMailbox: Bool) async throws {
        let date = Date(timeIntervalSince1970: 1_760_000_000)
        let header = MessageHeader(id: "old", threadID: "t", folderID: "INBOX", from: Correspondent(email: "s@example.org"),
                                   subject: "Old", snippet: "", date: date)
        let backend = BoundedHeaderTrackingBackend(account: .preview, headersByFolderID: ["INBOX": [header]])
        backend.failsMailboxRead = failingMailbox
        let coordinator = NewMailNotificationCoordinator(refreshBackends: { _ in nil }, postNotification: { _ in
            Issue.record("A cached message was redelivered")
        }, deliveredRoutes: { [] }, applyBadgeCount: { _ in })
        _ = await coordinator.performBackgroundRefreshWithNotifications(backends: [backend])
        let requests = backend.boundedRequests
        #expect(requests.count == 2)
        #expect(requests.first?.limit == 1)
        let cutoff = try #require(requests.last?.since)
        #expect(cutoff.timeIntervalSince1970 > date.timeIntervalSince1970)
        #expect(backend.unboundedCallCount == 0)
    }

    @Test("background refresh diffs new unread Inbox arrivals, filters alerts, dismisses read mail, and updates badge")
    func backgroundRefreshPostsNewArrivalsDismissesReadAndUpdatesBadge() async {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox, unreadCount: 1, totalCount: 1)
        let staging = Folder(id: "ARCHIVE", name: "Archive", role: .archive, unreadCount: 2, totalCount: 2)
        let oldUnread = MessageHeader(
            id: "m-old-unread",
            threadID: "t-old",
            folderID: inbox.id,
            from: Correspondent(name: "Alice", email: "alice@example.org"),
            subject: "Old unread",
            snippet: "Read elsewhere",
            date: now.addingTimeInterval(-3600),
            isRead: false
        )
        let promo = MessageHeader(
            id: "m-promo",
            threadID: "t-promo",
            folderID: staging.id,
            from: Correspondent(name: "Store Deals", email: "promo@shop.example"),
            subject: "50% off sale newsletter",
            snippet: "Unsubscribe anytime",
            date: now.addingTimeInterval(-10),
            isRead: false
        )
        let vip = MessageHeader(
            id: "m-vip",
            threadID: "t-vip",
            folderID: staging.id,
            from: Correspondent(name: "VIP Partner", email: "vip@example.org"),
            subject: "Lunch today?",
            snippet: "Are you free at noon?",
            date: now,
            isRead: false
        )

        let backend = MockBackend(
            account: BrevAccount(
                id: "acct-gmail",
                displayName: "Henrik",
                emailAddress: "henrik@ogard.no",
                backendIdentifier: BrevAccount.gmailAPIBackendIdentifier
            ),
            extendedCapabilities: [.cachedMessageHeaders],
            folders: [inbox, staging],
            messagesByFolder: [
                inbox.id: [oldUnread],
                staging.id: [promo, vip]
            ],
            automaticDeliveryEnabled: false
        )
        backend.freshDeliveryMessageIDsHandler = { _ in ["m-promo", "m-vip"] }

        var delivered: [NewMailAlertDelivery] = []
        var dismissed: [(accountID: String, messageIDs: [String])] = []
        var badges: [Int] = []

        var settings = NotificationSettings.defaults
        settings.notificationsEnabled = true
        settings.alertFilter = .primaryAndVIPs
        let vips = VIPSenderSettings(senders: [VIPSender(email: "vip@example.org")])

        let coordinator = NewMailNotificationCoordinator(
            notificationSettingsProvider: { settings },
            vipSettingsProvider: { vips },
            refreshBackends: { _ in
                // Simulate background sync: old unread becomes read, plus two new arrivals
                // (one newsletter filtered out under .primaryAndVIPs, one VIP message delivered).
                try? await backend.setRead(true, for: [oldUnread.id])
                try? await backend.move(messageIDs: [promo.id, vip.id], to: inbox)
                return nil
            },
            postNotification: { delivered.append($0) },
            dismissNotifications: { accountID, ids in
                dismissed.append((accountID: accountID, messageIDs: ids))
            },
            deliveredRoutes: {
                [NotificationMailRoute(accountID: backend.account.id, folderID: inbox.id, messageID: oldUnread.id)]
            },
            applyBadgeCount: { badges.append($0) },
            now: { now }
        )

        let failure = await coordinator.performBackgroundRefreshWithNotifications(backends: [backend])

        #expect(failure == nil)
        #expect(delivered.map(\.messageID) == ["m-vip"])
        #expect(delivered.first?.threadID == "t-vip")
        #expect(dismissed.count == 1)
        #expect(dismissed.first?.accountID == "acct-gmail")
        #expect(dismissed.first?.messageIDs == ["m-old-unread"])
        #expect(badges.last == 2)
    }

    @Test("live backend event deduplicates repeated arrivals, ignores non-Inbox, and dismisses read/deleted mail")
    func liveEventDeliversOnceIgnoresNonInboxAndDismissesReadAndDeleted() async throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox, unreadCount: 1, totalCount: 1)
        let sent = Folder(id: "SENT", name: "Sent", role: .sent, unreadCount: 0, totalCount: 0)
        let backend = MockBackend(
            account: BrevAccount(
                id: "acct-1",
                displayName: "Work",
                emailAddress: "work@example.org"
            ),
            extendedCapabilities: [.cachedMessageHeaders],
            folders: [inbox, sent],
            messagesByFolder: [
                inbox.id: [
                    MessageHeader(
                        id: "m-1",
                        threadID: "t-1",
                        folderID: inbox.id,
                        from: Correspondent(name: "Sam", email: "sam@example.org"),
                        subject: "Design doc",
                        snippet: "Ready for review",
                        date: now,
                        isRead: false
                    )
                ],
                sent.id: []
            ],
            automaticDeliveryEnabled: false
        )

        var delivered: [NewMailAlertDelivery] = []
        var dismissed: [[String]] = []

        let coordinator = NewMailNotificationCoordinator(
            notificationSettingsProvider: { .defaults },
            vipSettingsProvider: { .defaults },
            postNotification: { delivered.append($0) },
            dismissNotifications: { _, ids in dismissed.append(ids) },
            applyBadgeCount: { _ in },
            now: { now }
        )

        // Non-Inbox addition is ignored.
        await coordinator.handleBackendEvent(
            .messagesAdded(folderID: "SENT", messageIDs: ["m-sent"]),
            from: backend,
            allBackends: [backend]
        )
        #expect(delivered.isEmpty)

        // Inbox addition delivers once; duplicate arrival is deduplicated.
        await coordinator.handleBackendEvent(
            .messagesAdded(folderID: "INBOX", messageIDs: ["m-1"]),
            from: backend,
            allBackends: [backend]
        )
        await coordinator.handleBackendEvent(
            .messagesAdded(folderID: "INBOX", messageIDs: ["m-1"]),
            from: backend,
            allBackends: [backend]
        )
        #expect(delivered.map(\.messageID) == ["m-1"])

        // Marking m-1 read elsewhere auto-dismisses its notification.
        try await backend.setRead(true, for: ["m-1"])
        await coordinator.handleBackendEvent(
            .messagesUpdated(folderID: "INBOX", messageIDs: ["m-1"]),
            from: backend,
            allBackends: [backend]
        )
        await coordinator.handleBackendEvent(
            .messagesRemoved(folderID: "INBOX", messageIDs: ["m-2"]),
            from: backend,
            allBackends: [backend]
        )
        #expect(dismissed == [["m-1"], ["m-2"]])
    }

    private nonisolated static func inboxMail(
        _ uid: Int, minutesAfterStart: Double, from email: String = "s@example.org"
    ) -> MessageHeader {
        MessageHeader(
            id: "INBOX:\(uid)", threadID: "t\(uid)", folderID: "INBOX", from: Correspondent(email: email),
            subject: "Mail \(uid)", snippet: "",
            date: Date(timeIntervalSince1970: 1_760_000_000 + minutesAfterStart * 60), isRead: false
        )
    }

    /// Seven new messages, with the VIP's as the oldest, past the five alerts of one check.
    private nonisolated static let busyArrivals: [MessageHeader] = (2 ... 8).map { uid in
        inboxMail(uid, minutesAfterStart: Double(uid), from: uid == 2 ? "vip@example.org" : "s@example.org")
    }

    private func vipCoordinator(
        filter: NotificationAlertFilter,
        refresh: @escaping @Sendable () async -> Void = {},
        onPost: @escaping @MainActor (String) -> Void
    ) -> NewMailNotificationCoordinator {
        var settings = NotificationSettings.defaults
        settings.alertFilter = filter
        return NewMailNotificationCoordinator(
            notificationSettingsProvider: { settings },
            vipSettingsProvider: { VIPSenderSettings(senders: [VIPSender(email: "vip@example.org")]) },
            refreshBackends: { _ in await refresh(); return nil },
            postNotification: { onPost($0.messageID) }, deliveredRoutes: { [] }, applyBadgeCount: { _ in }
        )
    }

    @Test("a background check alerts for a VIP behind five newer messages", arguments: [
        (NotificationAlertFilter.vipsOnly, 1), (.allInbox, 5),
    ])
    func backgroundCheckFindsVIPInBusyInbox(filter: NotificationAlertFilter, count: Int) async {
        let backend = BoundedHeaderTrackingBackend(
            account: .preview, headersByFolderID: ["INBOX": [Self.inboxMail(1, minutesAfterStart: 0)]]
        )
        var posted: [String] = []
        let coordinator = vipCoordinator(filter: filter, refresh: {
            Self.busyArrivals.forEach(backend.insert)
        }, onPost: { posted.append($0) })
        _ = await coordinator.performBackgroundRefreshWithNotifications(backends: [backend])
        #expect(posted.contains("INBOX:2"))
        #expect(posted.count == count)
    }

    @Test("live arrivals alert for a VIP behind five newer messages", arguments: [
        (NotificationAlertFilter.vipsOnly, 1), (.allInbox, 5),
    ])
    func liveArrivalsFindVIPInBusyInbox(filter: NotificationAlertFilter, count: Int) async {
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox, unreadCount: 7, totalCount: 7)
        let backend = MockBackend(
            account: .preview, extendedCapabilities: [.cachedMessageHeaders], folders: [inbox],
            messagesByFolder: [inbox.id: Self.busyArrivals], automaticDeliveryEnabled: false
        )
        var posted: [String] = []
        let coordinator = vipCoordinator(filter: filter) { posted.append($0) }
        await coordinator.handleBackendEvent(
            .messagesAdded(folderID: inbox.id, messageIDs: Self.busyArrivals.reversed().map(\.id)),
            from: backend, allBackends: [backend]
        )
        #expect(posted.contains("INBOX:2"))
        #expect(posted.count == count)
    }

    // A full run keeps the main actor busy for over a minute. The limit only ends a hang.
    @Test("an account that is still refreshing does not hold back alerts from another account", .timeLimit(.minutes(5)))
    func slowAccountDoesNotHoldBackOthers() async {
        let fast = BoundedHeaderTrackingBackend(
            account: .preview, headersByFolderID: ["INBOX": [Self.inboxMail(1, minutesAfterStart: 0)]]
        )
        let slow = BoundedHeaderTrackingBackend(
            account: BrevAccount(id: "slow", displayName: "Slow", emailAddress: "slow@example.org"),
            headersByFolderID: ["INBOX": [Self.inboxMail(1, minutesAfterStart: 0)]]
        )
        let (release, releaseSlow) = AsyncStream<Void>.makeStream()
        let (alerts, alerted) = AsyncStream<String>.makeStream()
        let coordinator = NewMailNotificationCoordinator(
            notificationSettingsProvider: { .defaults },
            refreshBackends: { backends in
                for backend in backends where backend.account.id == fast.account.id {
                    fast.insert(Self.inboxMail(2, minutesAfterStart: 1))
                }
                if backends.contains(where: { $0.account.id == slow.account.id }) {
                    for await _ in release {}
                }
                return nil
            },
            postNotification: { alerted.yield($0.accountID) },
            deliveredRoutes: { [] }, applyBadgeCount: { _ in }
        )
        let run = Task { await coordinator.performBackgroundRefreshWithNotifications(backends: [slow, fast]) }
        var iterator = alerts.makeAsyncIterator()
        #expect(await iterator.next() == fast.account.id)
        releaseSlow.finish()
        _ = await run.value
    }

    @Test("mail saved while an account is still refreshing is announced before the refresh ends", .timeLimit(.minutes(5)))
    func announcesSavedMailDuringLongRefresh() async {
        let backend = BoundedHeaderTrackingBackend(
            account: .preview, headersByFolderID: ["INBOX": [Self.inboxMail(1, minutesAfterStart: 0)]]
        )
        let (release, releaseRefresh) = AsyncStream<Void>.makeStream()
        let (alerts, alerted) = AsyncStream<String>.makeStream()
        var posted: [String] = []
        let coordinator = NewMailNotificationCoordinator(
            notificationSettingsProvider: { .defaults },
            refreshBackends: { _ in
                backend.insert(Self.inboxMail(2, minutesAfterStart: 1))
                for await _ in release {}
                return nil
            },
            postNotification: { posted.append($0.messageID); alerted.yield($0.messageID) },
            deliveredRoutes: { [] }, applyBadgeCount: { _ in }
        )
        coordinator.interimAnnouncementDelay = .milliseconds(20)
        let run = Task { await coordinator.performBackgroundRefreshWithNotifications(backends: [backend]) }
        var iterator = alerts.makeAsyncIterator()
        #expect(await iterator.next() == "INBOX:2")
        releaseRefresh.finish()
        _ = await run.value
        #expect(posted == ["INBOX:2"])
    }

    /// Leaves the store as iOS does when it ends the process halfway through a refresh:
    /// the mail is saved, and nothing was announced.
    private func interruptRefresh(
        of backend: BoundedHeaderTrackingBackend,
        saving header: MessageHeader,
        store: PendingNewMailRefreshStore
    ) async throws {
        let baseline = try #require(await CachedInboxBaseline.snapshot(for: backend))
        store.begin(baseline: baseline, startedAt: Date(timeIntervalSince1970: 1_760_000_000))
        backend.insert(header)
    }

    private func makeCoordinator(
        store: PendingNewMailRefreshStore,
        refresh: @escaping @Sendable () async -> Void = {},
        onPost: @escaping @MainActor (String) -> Void
    ) -> NewMailNotificationCoordinator {
        let coordinator = NewMailNotificationCoordinator(
            notificationSettingsProvider: { .defaults }, refreshBackends: { _ in await refresh(); return nil },
            postNotification: { onPost($0.messageID) }, deliveredRoutes: { [] }, applyBadgeCount: { _ in }
        )
        coordinator.pendingRefreshes = store
        return coordinator
    }

    private func makeStore() throws -> PendingNewMailRefreshStore {
        try PendingNewMailRefreshStore(defaults: #require(UserDefaults(suiteName: "PendingNewMail-\(UUID().uuidString)")))
    }

    @Test("mail saved by an interrupted refresh is announced once by the next one")
    func announcesMailFromInterruptedRefreshOnce() async throws {
        let backend = BoundedHeaderTrackingBackend(
            account: .preview, headersByFolderID: ["INBOX": [Self.inboxMail(1, minutesAfterStart: 0)]]
        )
        let store = try makeStore()
        try await interruptRefresh(of: backend, saving: Self.inboxMail(2, minutesAfterStart: 1), store: store)
        var posted: [String] = []
        // A new coordinator each time stands for a new process.
        for _ in 0 ..< 2 {
            let coordinator = makeCoordinator(store: store) { posted.append($0) }
            _ = await coordinator.performBackgroundRefreshWithNotifications(backends: [backend])
        }
        #expect(posted == ["INBOX:2"])
        #expect(store.pendingRefresh(accountID: backend.account.id) == nil)
    }

    @Test("a cancelled refresh keeps its starting point and does not announce the same mail twice")
    func cancelledRefreshKeepsStartingPoint() async throws {
        let backend = BoundedHeaderTrackingBackend(
            account: .preview, headersByFolderID: ["INBOX": [Self.inboxMail(1, minutesAfterStart: 0)]]
        )
        let store = try makeStore()
        var posted: [String] = []
        let (started, didStart) = AsyncStream<Void>.makeStream()
        let first = makeCoordinator(store: store, refresh: {
            backend.insert(Self.inboxMail(2, minutesAfterStart: 1))
            didStart.yield()
            try? await Task.sleep(for: .seconds(60))
        }, onPost: { posted.append($0) })
        let run = Task { await first.performBackgroundRefreshWithNotifications(backends: [backend]) }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        run.cancel()
        _ = await run.value
        #expect(store.pendingRefresh(accountID: backend.account.id) != nil)

        let second = makeCoordinator(store: store, refresh: {
            backend.insert(Self.inboxMail(3, minutesAfterStart: 2))
        }, onPost: { posted.append($0) })
        _ = await second.performBackgroundRefreshWithNotifications(backends: [backend])
        #expect(posted.sorted() == ["INBOX:2", "INBOX:3"])
        #expect(store.pendingRefresh(accountID: backend.account.id) == nil)
    }

    @Test("opening the app drops what an interrupted refresh left, so mail already in view is not announced")
    func openingAppDiscardsInterruptedRefresh() async throws {
        let backend = BoundedHeaderTrackingBackend(
            account: .preview, headersByFolderID: ["INBOX": [Self.inboxMail(1, minutesAfterStart: 0)]]
        )
        let store = try makeStore()
        try await interruptRefresh(of: backend, saving: Self.inboxMail(2, minutesAfterStart: 1), store: store)
        let coordinator = makeCoordinator(store: store) { Issue.record("Announced \($0) after the app was opened") }
        coordinator.discardInterruptedRefreshes()
        _ = await coordinator.performBackgroundRefreshWithNotifications(backends: [backend])
    }

    @Test("mail another part of the app announced is not announced again after an interruption")
    func skipsMailAnnouncedElsewhere() async throws {
        let backend = BoundedHeaderTrackingBackend(
            account: .preview, headersByFolderID: ["INBOX": [Self.inboxMail(1, minutesAfterStart: 0)]]
        )
        let store = try makeStore()
        try await interruptRefresh(of: backend, saving: Self.inboxMail(2, minutesAfterStart: 1), store: store)
        store.recordAnnounced(accountID: backend.account.id, messageID: "INBOX:2")
        let coordinator = makeCoordinator(store: store) { Issue.record("Announced \($0) twice") }
        _ = await coordinator.performBackgroundRefreshWithNotifications(backends: [backend])
    }

    @Test("post-first-account permission prompt runs once for real accounts and stays silent in mock mode")
    func firstAccountPermissionPromptPolicy() async {
        var requestCount = 0
        let coordinator = NewMailNotificationCoordinator(
            notificationSettingsProvider: { .defaults },
            authorizationStatusProvider: { .notDetermined },
            requestAuthorizationHandler: {
                requestCount += 1
                return .authorized
            },
            canUseSystemNotificationCenter: { true }
        )

        // Mock mode and zero-account sessions never prompt.
        let mockResult = await coordinator.requestAuthorizationAfterFirstAccountIfNeeded(
            hasRealAccounts: true,
            isMockMode: true
        )
        let emptyResult = await coordinator.requestAuthorizationAfterFirstAccountIfNeeded(
            hasRealAccounts: false,
            isMockMode: false
        )
        #expect(!mockResult)
        #expect(!emptyResult)
        #expect(requestCount == 0)

        // First real account prompts exactly once.
        let firstReal = await coordinator.requestAuthorizationAfterFirstAccountIfNeeded(
            hasRealAccounts: true,
            isMockMode: false
        )
        let secondCall = await coordinator.requestAuthorizationAfterFirstAccountIfNeeded(
            hasRealAccounts: true,
            isMockMode: false
        )
        #expect(firstReal)
        #expect(!secondCall)
        #expect(requestCount == 1)
    }
}
