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
