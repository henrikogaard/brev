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
import os
import Testing
import UserNotifications

@Suite("BrevNotificationDelegate")
struct BrevNotificationDelegateTests {
    @Test("cold-launch inline reply waits for handler installation")
    func coldLaunchReplyWaitsForHandlerInstallation() async {
        let delegate = BrevNotificationDelegate()
        let recorder = NotificationReplyRecorder()
        let route = NotificationMailRoute(
            accountID: "acct-1",
            folderID: "inbox",
            messageID: "msg-1"
        )

        #expect(await recorder.replies.isEmpty)
        await withCheckedContinuation { completion in
            delegate.handleReply(
                route: route,
                userText: "  Thanks!  ",
                completionHandler: { completion.resume() }
            )

            #expect(delegate.pendingReplyCount == 1)

            delegate.onReply = { route, text in
                await recorder.record(route: route, text: text)
            }
        }

        #expect(delegate.pendingReplyCount == 0)
        #expect(await recorder.replies == [NotificationReplyRecord(route: route, text: "Thanks!")])
    }

    @Test("cold-launch mark-as-read and archive actions wait for async handlers")
    func coldLaunchMarkReadAndArchiveWaitForHandlers() async {
        let delegate = BrevNotificationDelegate()
        let recorder = NotificationActionRecorder()
        let markReadRoute = NotificationMailRoute(
            accountID: "acct-1",
            folderID: "inbox",
            messageID: "msg-read"
        )
        let archiveRoute = NotificationMailRoute(
            accountID: "acct-1",
            folderID: "inbox",
            messageID: "msg-archive"
        )

        await withCheckedContinuation { completion in
            delegate.handleMarkRead(route: markReadRoute) {
                completion.resume()
            }
            #expect(delegate.pendingMarkReadCount == 1)
            delegate.onMarkRead = { route in
                await recorder.recordMarkRead(route)
            }
        }

        await withCheckedContinuation { completion in
            delegate.handleArchive(route: archiveRoute) {
                completion.resume()
            }
            #expect(delegate.pendingArchiveCount == 1)
            delegate.onArchive = { route in
                await recorder.recordArchive(route)
            }
        }

        #expect(delegate.pendingMarkReadCount == 0)
        #expect(delegate.pendingArchiveCount == 0)
        #expect(await recorder.markedRead == [markReadRoute])
        #expect(await recorder.archived == [archiveRoute])
    }

    private static let route = NotificationMailRoute(accountID: "acct-1", folderID: "inbox", messageID: "msg-1")

    @Test("only a tap on the alert opens its message, and swiping it away does not", arguments: [
        (UNNotificationDefaultActionIdentifier, true),
        (UNNotificationDismissActionIdentifier, false),
        ("unknown", false),
    ])
    func onlyTapOpensMessage(actionIdentifier: String, opens: Bool) {
        let delegate = BrevNotificationDelegate()
        var opened: [NotificationMailRoute] = []
        var completions = 0
        delegate.onOpen = { opened.append($0) }
        delegate.handleResponse(actionIdentifier: actionIdentifier, userText: nil, route: Self.route) { completions += 1 }
        #expect(opened == (opens ? [Self.route] : []))
        #expect(completions == 1)
    }

    @Test("a tap that launches Brev opens its message once the mail window is ready")
    func coldLaunchTapWaitsForHandler() {
        let delegate = BrevNotificationDelegate()
        var opened: [NotificationMailRoute] = []
        delegate.handleResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier, userText: nil, route: Self.route
        ) {}
        delegate.onOpen = { opened.append($0) }
        #expect(opened == [Self.route])
        // A window that opens later must not open the message again.
        delegate.onOpen = { opened.append($0) }
        #expect(opened == [Self.route])
    }

    @Test("the settings link in the system opens Brev's settings, also when it launches Brev")
    func settingsLinkOpensSettings() {
        let delegate = BrevNotificationDelegate()
        let count = OSAllocatedUnfairLock(initialState: 0)
        delegate.handleOpenSettings()
        delegate.onOpenSettings = { count.withLock { $0 += 1 } }
        #expect(count.withLock { $0 } == 1)
        delegate.onOpenSettings = { count.withLock { $0 += 1 } }
        #expect(count.withLock { $0 } == 1)
        delegate.handleOpenSettings()
        #expect(count.withLock { $0 } == 2)
    }
}

private actor NotificationActionRecorder {
    private(set) var markedRead: [NotificationMailRoute] = []
    private(set) var archived: [NotificationMailRoute] = []

    func recordMarkRead(_ route: NotificationMailRoute) {
        markedRead.append(route)
    }

    func recordArchive(_ route: NotificationMailRoute) {
        archived.append(route)
    }
}

private struct NotificationReplyRecord: Equatable, Sendable {
    let route: NotificationMailRoute
    let text: String
}

private actor NotificationReplyRecorder {
    private(set) var replies: [NotificationReplyRecord] = []

    func record(route: NotificationMailRoute, text: String) {
        replies.append(NotificationReplyRecord(route: route, text: text))
    }
}
