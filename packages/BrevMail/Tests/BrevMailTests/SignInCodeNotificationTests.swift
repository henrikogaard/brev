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
import UserNotifications

@MainActor
private final class MockSignInNotificationScheduler: SignInCodeNotificationScheduling {
    struct PostedNotification: Equatable {
        let identifier: String
        let payload: SignInCodeNotificationPolicy.Payload
    }

    var posted: [PostedNotification] = []
    var beforeDelivery: (() -> Void)?
    var removedIdentifiers: [[String]] = []
    var removedAccountIDs: [String] = []
    var expiredPruneCutoffs: [Date] = []

    func postSignInNotification(
        identifier: String,
        payload: SignInCodeNotificationPolicy.Payload
    ) async {
        beforeDelivery?()
        posted.append(PostedNotification(identifier: identifier, payload: payload))
    }

    func removeSignInNotifications(withIdentifiers identifiers: [String]) {
        removedIdentifiers.append(identifiers)
    }

    func removeAllSignInNotifications(forAccountID accountID: String) async {
        removedAccountIDs.append(accountID)
    }

    func removeExpiredSignInNotifications(olderThan cutoff: Date) async {
        expiredPruneCutoffs.append(cutoff)
    }
}

@MainActor
private final class RecordingSignInPasteboard: SignInCodePasteboardWriting {
    var written: [String] = []
    private var changeCount = 0

    func writeConcealed(_ value: String) -> Int {
        written.append(value)
        changeCount += 1
        return changeCount
    }

    func clearIfUnchanged(expectedChangeCount: Int) {
        if changeCount == expectedChangeCount {
            written.removeAll()
        }
    }
}

@Suite("Sign-in code iOS notifications (ADR-0088)")
@MainActor
struct SignInCodeNotificationTests {
    @Test("notification payload excludes raw codes and magic-link URLs from every field")
    func payloadExcludesSecrets() {
        let codePresentation = SignInCodePresentation(
            accountID: "acct-1",
            messageID: "msg-code",
            folderID: "INBOX",
            sender: "Acme Security",
            content: .code("839204"),
            timeout: 60
        )
        let codePayload = SignInCodeNotificationPolicy.contentPayload(for: codePresentation)
        #expect(codePayload.title == "Acme Security")
        #expect(codePayload.categoryIdentifier == SignInCodeNotificationPolicy.codeCategoryIdentifier)
        #expect(!codePayload.title.contains("839204"))
        #expect(!codePayload.body.contains("839204"))
        #expect(!codePayload.threadIdentifier.contains("839204"))
        #expect(!codePayload.userInfo.values.contains { $0.contains("839204") })
        #expect(NotificationRoutingPolicy.route(from: codePayload.userInfo) == NotificationMailRoute(
            accountID: "acct-1",
            folderID: "INBOX",
            messageID: "msg-code"
        ))

        let secretURL = "https://auth.example.com/magic?token=super-secret-xyz"
        let linkPresentation = SignInCodePresentation(
            accountID: "acct-1",
            messageID: "msg-link",
            folderID: "INBOX",
            sender: "Acme",
            content: .link(destination: secretURL, host: "auth.example.com"),
            timeout: 60
        )
        let linkPayload = SignInCodeNotificationPolicy.contentPayload(for: linkPresentation)
        #expect(linkPayload.categoryIdentifier == SignInCodeNotificationPolicy.linkCategoryIdentifier)
        #expect(!linkPayload.title.contains("super-secret-xyz"))
        #expect(!linkPayload.body.contains("super-secret-xyz"))
        #expect(!linkPayload.body.contains("auth.example.com"))
        #expect(!linkPayload.userInfo.values.contains { $0.contains("super-secret-xyz") || $0.contains("auth.example.com") })
    }

    @Test("Copy code and Open link actions enforce biometric auth and correct foregrounding")
    func notificationActionsRequireAuthentication() {
        let copyAction = SignInCodeNotificationPolicy.makeCopyCodeAction()
        #expect(copyAction.identifier == SignInCodeNotificationPolicy.copyCodeActionIdentifier)
        #expect(copyAction.options.contains(.authenticationRequired))
        #expect(!copyAction.options.contains(.foreground))

        let openAction = SignInCodeNotificationPolicy.makeOpenLinkAction()
        #expect(openAction.identifier == SignInCodeNotificationPolicy.openLinkActionIdentifier)
        #expect(openAction.options.contains(.authenticationRequired))
        #expect(openAction.options.contains(.foreground))

        let codeCategory = SignInCodeNotificationPolicy.makeCodeCategory()
        #expect(codeCategory.identifier == SignInCodeNotificationPolicy.codeCategoryIdentifier)
        #expect(codeCategory.hiddenPreviewsBodyPlaceholder == "Sign-in code")
        #expect(codeCategory.actions.map(\.identifier) == [SignInCodeNotificationPolicy.copyCodeActionIdentifier])

        let linkCategory = SignInCodeNotificationPolicy.makeLinkCategory()
        #expect(linkCategory.identifier == SignInCodeNotificationPolicy.linkCategoryIdentifier)
        #expect(linkCategory.hiddenPreviewsBodyPlaceholder == "Sign-in link")
        #expect(linkCategory.actions.map(\.identifier) == [SignInCodeNotificationPolicy.openLinkActionIdentifier])
    }

    @Test("Copy code reports the used message; a refused copy and a cancelled link do not")
    func copyCodeReportsUsedMessage() async {
        let (provenanceDefaults, suiteName) = isolatedProvenanceDefaults()
        defer { provenanceDefaults.removePersistentDomain(forName: suiteName) }
        var codesEnabled = true
        let presenter = SignInCodeNotificationPresenter(
            scheduler: MockSignInNotificationScheduler(),
            pasteboard: RecordingSignInPasteboard(),
            settings: {
                var consent = SignInCodeSettings()
                consent.setAccountOverride(accountID: "acct-1", codesEnabled: codesEnabled, linksEnabled: true)
                return consent
            },
            now: { Date(timeIntervalSince1970: 1_700_000_000) },
            provenanceDefaults: provenanceDefaults
        )
        var used: [SignInCodeUsedMessage] = []
        presenter.onUsed = { used.append($0) }
        func present(_ id: String, _ content: SignInCodePresentation.Content) {
            presenter.present(SignInCodePresentation(
                accountID: "acct-1",
                messageID: id,
                folderID: "INBOX",
                sender: "Linear",
                content: content,
                timeout: 60
            ))
        }

        codesEnabled = false
        present("refused", .code("111222"))
        let refused = await presenter.handleCopyCodeAction(
            route: NotificationMailRoute(accountID: "acct-1", folderID: "INBOX", messageID: "refused")
        )
        #expect(!refused)
        #expect(used.isEmpty)

        codesEnabled = true
        present("link", .link(destination: "https://example.com/in", host: "example.com"))
        let confirmation = await presenter.handleOpenLinkAction(
            route: NotificationMailRoute(accountID: "acct-1", folderID: "INBOX", messageID: "link")
        )
        // Showing the confirmation, or cancelling it, never acts on the message.
        #expect(confirmation?.folderID == "INBOX")
        if let confirmation { presenter.clearPendingLinkConfirmation(id: confirmation.id) }
        #expect(used.isEmpty)

        if let confirmation {
            #expect(!presenter.openConfirmedLink(confirmation) { _ in Issue.record("Canceled link opened") })
        }
        #expect(used.isEmpty)

        present("copied", .code("482913"))
        let copied = await presenter.handleCopyCodeAction(
            route: NotificationMailRoute(accountID: "acct-1", folderID: "INBOX", messageID: "copied")
        )
        #expect(copied)
        #expect(used.last == SignInCodeUsedMessage(accountID: "acct-1", messageID: "copied", folderID: "INBOX"))
    }

    @Test("a pending link expires with the original receipt even after a cold start", arguments: [false, true])
    func pendingLinkExpiry(cold: Bool) async throws {
        let (defaults, name) = isolatedProvenanceDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let receipt = Date(timeIntervalSince1970: 1_700_000_000)
        var current = receipt
        var consent = SignInCodeSettings()
        consent.setAccountOverride(accountID: "a", codesEnabled: true, linksEnabled: true)
        func makePresenter() -> SignInCodeNotificationPresenter {
            SignInCodeNotificationPresenter(
                scheduler: MockSignInNotificationScheduler(), pasteboard: RecordingSignInPasteboard(),
                settings: { consent }, now: { current }, provenanceDefaults: defaults
            )
        }
        let route = NotificationMailRoute(accountID: "a", folderID: "inbox", messageID: "m")
        let link = SignInCodePresentation(
            accountID: "a", messageID: "m", sender: "Example",
            content: .link(destination: "https://login.example.test/start", host: "login.example.test"), timeout: 60
        )
        let original = makePresenter()
        original.present(link)
        current = receipt.addingTimeInterval(599)
        let presenter = cold ? makePresenter() : original
        presenter.backgroundReextractor = { _ in link }
        let pending = try #require(await presenter.handleOpenLinkAction(route: route))
        #expect(presenter.pendingLinkConfirmation == pending)
        current = receipt.addingTimeInterval(600)
        presenter.pruneExpired()
        #expect(presenter.pendingLinkConfirmation == nil)
    }

    @Test("only the current consented link can open once", arguments: ["expired", "disabled", "replaced", "valid"])
    func confirmOnlyCurrentLink(scenario: String) async throws {
        let (defaults, name) = isolatedProvenanceDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var consent = SignInCodeSettings()
        consent.setAccountOverride(accountID: "a", codesEnabled: true, linksEnabled: true)
        var current = Date(timeIntervalSince1970: 1_700_000_000)
        let presenter = SignInCodeNotificationPresenter(
            scheduler: MockSignInNotificationScheduler(), pasteboard: RecordingSignInPasteboard(),
            settings: { consent }, now: { current }, provenanceDefaults: defaults
        )
        let route = NotificationMailRoute(accountID: "a", folderID: "inbox", messageID: "m")
        let link = SignInCodePresentation(
            accountID: "a", messageID: "m", sender: "Example",
            content: .link(destination: "https://login.example.test/start", host: "login.example.test"),
            timeout: 60, senderDomain: "example.test"
        )
        var used: [String] = []
        var opened: [URL] = []
        presenter.onUsed = { used.append($0.messageID) }
        presenter.present(link)
        let first = try #require(await presenter.handleOpenLinkAction(route: route))
        if scenario == "expired" { current = current.addingTimeInterval(600) }
        if scenario == "disabled" { consent.setAccountOverride(accountID: "a", codesEnabled: true, linksEnabled: false) }
        if scenario == "replaced" {
            presenter.present(link)
            let next = try #require(await presenter.handleOpenLinkAction(route: route))
            #expect(next.id != first.id)
            presenter.clearPendingLinkConfirmation(id: first.id)
            #expect(!presenter.openConfirmedLink(first) { opened.append($0) })
            #expect(presenter.pendingLinkConfirmation == next)
            presenter.present(SignInCodePresentation(
                accountID: "a", messageID: "another", sender: "Example", content: .code("111222"),
                timeout: 60, senderDomain: "different.test"
            ))
            #expect(presenter.pendingLinkConfirmation == next)
            presenter.present(SignInCodePresentation(
                accountID: "a", messageID: "new", sender: "Example", content: .code("111222"),
                timeout: 60, senderDomain: "example.test"
            ))
            #expect(presenter.pendingLinkConfirmation == nil)
        }
        let accepted = presenter.openConfirmedLink(first) { opened.append($0) }
        #expect(accepted == (scenario == "valid"))
        #expect(!presenter.openConfirmedLink(first) { opened.append($0) })
        #expect(presenter.pendingLinkConfirmation == nil)
        if accepted {
            for _ in 0 ..< 100 where used.isEmpty {
                await Task.yield()
            }
            #expect(opened.map(\.absoluteString) == ["https://login.example.test/start"])
            #expect(used == ["m"])
        } else {
            #expect(opened.isEmpty)
            #expect(used.isEmpty)
        }
    }

    private func isolatedProvenanceDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "eu.brevmail.tests.signin-notif.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        return (defaults, suiteName)
    }

    @Test("Replacing a sign-in message revokes its delivery record only on that account")
    func replacedDelivery() async {
        let (defaults, suiteName) = isolatedProvenanceDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let scheduler = MockSignInNotificationScheduler()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var consent = SignInCodeSettings()
        consent.setAccountOverride(accountID: "a", codesEnabled: true, linksEnabled: true)
        let pasteboard = RecordingSignInPasteboard()
        func makePresenter() -> SignInCodeNotificationPresenter {
            SignInCodeNotificationPresenter(
                scheduler: scheduler,
                pasteboard: pasteboard,
                settings: { consent },
                now: { date },
                provenanceDefaults: defaults
            )
        }
        let presenter = makePresenter()
        for (account, id, sender) in [("a", "old", " Acme "), ("b", "other", "Acme"), ("a", "new", "ACME")] {
            presenter.present(SignInCodePresentation(
                accountID: account, messageID: id, sender: sender, content: .code("111222"), timeout: 60,
                senderDomain: "example.test"
            ))
        }
        presenter.present(SignInCodePresentation(
            accountID: "a", messageID: "separate", sender: "Acme", content: .code("111222"), timeout: 60,
            senderDomain: "separate.test"
        ))
        await presenter.settlePosts()
        let posted = scheduler.posted.compactMap { $0.payload.userInfo["messageID"] }
        #expect(posted.sorted() == ["new", "other", "separate"])
        #expect(!scheduler.posted.contains { $0.payload.userInfo.values.contains("separate.test") })
        let relaunched = makePresenter()
        #expect(!relaunched.hasValidDeliveredProvenance(accountID: "a", messageID: "old"))
        #expect(relaunched.hasValidDeliveredProvenance(accountID: "a", messageID: "new"))
        #expect(relaunched.hasValidDeliveredProvenance(accountID: "b", messageID: "other"))

        var reextracted: [String] = []
        relaunched.backgroundReextractor = { route in
            reextracted.append(route.messageID)
            return SignInCodePresentation(
                accountID: route.accountID, messageID: route.messageID, sender: "Acme", content: .code("111222"), timeout: 60
            )
        }
        let old = NotificationMailRoute(accountID: "a", folderID: "INBOX", messageID: "old")
        let new = NotificationMailRoute(accountID: "a", folderID: "INBOX", messageID: "new")
        #expect(await relaunched.handleOpenLinkAction(route: old) == nil)
        let copiedOld = await relaunched.handleCopyCodeAction(route: old)
        #expect(!copiedOld)
        #expect(reextracted.isEmpty && pasteboard.written.isEmpty)
        #expect(await relaunched.handleCopyCodeAction(route: new))
        #expect(reextracted == ["new"])
        #expect(pasteboard.written == ["111222"])
    }

    @Test("A cold action cannot consume a new presentation during re-extraction", arguments: ["one", "two"])
    func replacementDuringReextraction(newID: String) async {
        let (defaults, suiteName) = isolatedProvenanceDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let scheduler = MockSignInNotificationScheduler()
        var consent = SignInCodeSettings()
        consent.setAccountOverride(accountID: "a", codesEnabled: true, linksEnabled: false)
        let pasteboard = RecordingSignInPasteboard()
        func makePresenter() -> SignInCodeNotificationPresenter {
            SignInCodeNotificationPresenter(
                scheduler: scheduler, pasteboard: pasteboard, settings: { consent }, provenanceDefaults: defaults
            )
        }
        let old = SignInCodePresentation(
            accountID: "a", messageID: "one", sender: "Sender", content: .code("111222"), timeout: 60
        )
        let original = makePresenter()
        original.present(old)
        await original.settlePosts()
        let current = makePresenter()
        current.backgroundReextractor = { [weak current] _ in
            current?.present(SignInCodePresentation(
                accountID: "a", messageID: newID, sender: "Sender", content: .code("333444"), timeout: 60
            ))
            return old
        }
        let route = NotificationMailRoute(accountID: "a", folderID: "INBOX", messageID: "one")
        let copied = await current.handleCopyCodeAction(route: route)
        #expect(!copied)
        #expect(pasteboard.written.isEmpty)
        await current.settlePosts()
        let replacement = NotificationMailRoute(accountID: "a", folderID: "INBOX", messageID: newID)
        #expect(current.hasValidDeliveredProvenance(accountID: "a", messageID: newID))
        #expect(await current.handleCopyCodeAction(route: replacement))
        #expect(pasteboard.written == ["333444"])
    }

    @Test("A notification that finishes posting after dismissal is removed again")
    func dismissedDuringDelivery() async {
        let (defaults, suiteName) = isolatedProvenanceDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let scheduler = MockSignInNotificationScheduler()
        let presenter = SignInCodeNotificationPresenter(
            scheduler: scheduler,
            pasteboard: RecordingSignInPasteboard(),
            provenanceDefaults: defaults
        )
        scheduler.beforeDelivery = { [weak presenter] in presenter?.dismiss(accountID: "a") }
        presenter.present(SignInCodePresentation(
            accountID: "a", messageID: "first", sender: "Sender", content: .code("111222"), timeout: 60
        ))
        await presenter.settlePosts()
        let id = SignInCodeNotificationPolicy.notificationIdentifier(accountID: "a", messageID: "first")
        #expect(scheduler.posted.map(\.identifier) == [id])
        #expect(scheduler.removedIdentifiers == [[id], [id]])
        #expect(!presenter.hasValidDeliveredProvenance(accountID: "a", messageID: "first"))
    }

    @Test("Copy code copies concealed value, removes delivered notification, and drops in-memory entry")
    func copyCodeActionSuccess() async {
        let (provenanceDefaults, suiteName) = isolatedProvenanceDefaults()
        defer { provenanceDefaults.removePersistentDomain(forName: suiteName) }
        let scheduler = MockSignInNotificationScheduler()
        let pasteboard = RecordingSignInPasteboard()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var currentNow = baseDate
        var consent = SignInCodeSettings()
        consent.setAccountOverride(accountID: "acct-1", codesEnabled: true, linksEnabled: false)
        let presenter = SignInCodeNotificationPresenter(
            scheduler: scheduler,
            pasteboard: pasteboard,
            settings: { consent },
            now: { currentNow },
            provenanceDefaults: provenanceDefaults
        )
        presenter.present(SignInCodePresentation(
            accountID: "acct-1",
            messageID: "msg-1",
            folderID: "INBOX",
            sender: "Linear",
            content: .code("482913"),
            timeout: 60
        ))
        await presenter.settlePosts()
        #expect(scheduler.posted.count == 1)
        #expect(presenter.storedEntryCount == 1)

        currentNow = baseDate.addingTimeInterval(30)
        let copied = await presenter.handleCopyCodeAction(
            route: NotificationMailRoute(accountID: "acct-1", folderID: "INBOX", messageID: "msg-1")
        )
        #expect(copied)
        #expect(pasteboard.written == ["482913"])
        #expect(presenter.storedEntryCount == 0)
        let expectedID = SignInCodeNotificationPolicy.notificationIdentifier(accountID: "acct-1", messageID: "msg-1")
        #expect(scheduler.removedIdentifiers.contains([expectedID]))
    }

    @Test("Copy code fails closed when consent is withdrawn or 10-minute window expires")
    func copyCodeFailsClosedOnConsentOrExpiry() async {
        let (provenanceDefaults, suiteName) = isolatedProvenanceDefaults()
        defer { provenanceDefaults.removePersistentDomain(forName: suiteName) }
        let scheduler = MockSignInNotificationScheduler()
        let pasteboard = RecordingSignInPasteboard()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var currentNow = baseDate
        var codesEnabled = true
        let presenter = SignInCodeNotificationPresenter(
            scheduler: scheduler,
            pasteboard: pasteboard,
            settings: {
                var consent = SignInCodeSettings()
                consent.setAccountOverride(accountID: "acct-1", codesEnabled: codesEnabled, linksEnabled: false)
                return consent
            },
            now: { currentNow },
            provenanceDefaults: provenanceDefaults
        )

        // Withdrawn consent fails closed.
        presenter.present(SignInCodePresentation(
            accountID: "acct-1",
            messageID: "msg-consent",
            folderID: "INBOX",
            sender: "GitHub",
            content: .code("111222"),
            timeout: 60
        ))
        codesEnabled = false
        let deniedByConsent = await presenter.handleCopyCodeAction(
            route: NotificationMailRoute(accountID: "acct-1", folderID: "INBOX", messageID: "msg-consent")
        )
        #expect(!deniedByConsent)
        #expect(pasteboard.written.isEmpty)

        // Expired after 10 minutes fails closed.
        codesEnabled = true
        presenter.present(SignInCodePresentation(
            accountID: "acct-1",
            messageID: "msg-expired",
            folderID: "INBOX",
            sender: "GitHub",
            content: .code("333444"),
            timeout: 60
        ))
        currentNow = baseDate.addingTimeInterval(601)
        let deniedByExpiry = await presenter.handleCopyCodeAction(
            route: NotificationMailRoute(accountID: "acct-1", folderID: "INBOX", messageID: "msg-expired")
        )
        #expect(!deniedByExpiry)
        #expect(pasteboard.written.isEmpty)
    }

    @Test("Open link stages foreground host confirmation without leaking link in descriptions")
    func openLinkStagesHostConfirmation() async throws {
        let (provenanceDefaults, suiteName) = isolatedProvenanceDefaults()
        defer { provenanceDefaults.removePersistentDomain(forName: suiteName) }
        let scheduler = MockSignInNotificationScheduler()
        let pasteboard = RecordingSignInPasteboard()
        var consent = SignInCodeSettings()
        consent.setAccountOverride(accountID: "acct-1", codesEnabled: false, linksEnabled: true)
        let presenter = SignInCodeNotificationPresenter(
            scheduler: scheduler,
            pasteboard: pasteboard,
            settings: { consent },
            provenanceDefaults: provenanceDefaults
        )
        let urlString = "https://login.northwind.example/verify?t=secret999"
        presenter.present(SignInCodePresentation(
            accountID: "acct-1",
            messageID: "msg-link",
            folderID: "INBOX",
            sender: "Northwind",
            content: .link(destination: urlString, host: "login.northwind.example"),
            timeout: 60
        ))

        let confirmation = await presenter.handleOpenLinkAction(
            route: NotificationMailRoute(accountID: "acct-1", folderID: "INBOX", messageID: "msg-link")
        )
        let resolved = try #require(confirmation)
        #expect(presenter.pendingLinkConfirmation == resolved)
        #expect(resolved.host == "login.northwind.example")
        #expect(resolved.destinationURL?.absoluteString == urlString)
        #expect(resolved.alertMessage.contains("login.northwind.example"))
        #expect(!String(describing: resolved).contains("secret999"))
        #expect(!String(describing: presenter).contains("secret999"))
    }

    @Test("dismiss(accountID:) and pruneExpired() remove only targeted notifications")
    func dismissAndPruneCleanup() async {
        let (provenanceDefaults, suiteName) = isolatedProvenanceDefaults()
        defer { provenanceDefaults.removePersistentDomain(forName: suiteName) }
        let scheduler = MockSignInNotificationScheduler()
        let pasteboard = RecordingSignInPasteboard()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var currentNow = baseDate
        let presenter = SignInCodeNotificationPresenter(
            scheduler: scheduler,
            pasteboard: pasteboard,
            settings: { SignInCodeSettings() },
            now: { currentNow },
            provenanceDefaults: provenanceDefaults
        )
        presenter.present(SignInCodePresentation(
            accountID: "acct-1",
            messageID: "m1",
            folderID: "INBOX",
            sender: "One",
            content: .code("111111"),
            timeout: 60
        ))
        presenter.present(SignInCodePresentation(
            accountID: "acct-2",
            messageID: "m2",
            folderID: "INBOX",
            sender: "Two",
            content: .code("222222"),
            timeout: 60
        ))
        #expect(presenter.storedEntryCount == 2)

        presenter.dismiss(accountID: "acct-1")
        await Task.yield()
        #expect(presenter.storedEntryCount == 1)
        #expect(scheduler.removedAccountIDs == ["acct-1"])

        currentNow = baseDate.addingTimeInterval(605)
        presenter.pruneExpired()
        await Task.yield()
        #expect(presenter.storedEntryCount == 0)
        let m2ID = SignInCodeNotificationPolicy.notificationIdentifier(accountID: "acct-2", messageID: "m2")
        #expect(scheduler.removedIdentifiers.contains([m2ID]))
        #expect(scheduler.expiredPruneCutoffs.last == currentNow
            .addingTimeInterval(-SignInCodeNotificationPolicy.freshnessWindow))

        // Fresh presenter (simulating relaunch after process termination) still prunes delivered notifications.
        let relaunchedScheduler = MockSignInNotificationScheduler()
        let relaunchedPresenter = SignInCodeNotificationPresenter(
            scheduler: relaunchedScheduler,
            pasteboard: pasteboard,
            settings: { SignInCodeSettings() },
            now: { currentNow },
            provenanceDefaults: provenanceDefaults
        )
        relaunchedPresenter.pruneExpired()
        await Task.yield()
        #expect(relaunchedScheduler
            .expiredPruneCutoffs == [currentNow.addingTimeInterval(-SignInCodeNotificationPolicy.freshnessWindow)])
    }

    @Test("freshness window anchors to original message receivedAt date rather than presentation time")
    func freshnessAnchorsToReceivedDate() async {
        let (provenanceDefaults, suiteName) = isolatedProvenanceDefaults()
        defer { provenanceDefaults.removePersistentDomain(forName: suiteName) }
        let scheduler = MockSignInNotificationScheduler()
        let pasteboard = RecordingSignInPasteboard()
        let receivedDate = Date(timeIntervalSince1970: 1_700_000_000)
        // Presented when already 9 minutes old.
        var currentNow = receivedDate.addingTimeInterval(540)
        var consent = SignInCodeSettings()
        consent.setAccountOverride(accountID: "acct-1", codesEnabled: true, linksEnabled: false)
        let presenter = SignInCodeNotificationPresenter(
            scheduler: scheduler,
            pasteboard: pasteboard,
            settings: { consent },
            now: { currentNow },
            provenanceDefaults: provenanceDefaults
        )
        presenter.present(SignInCodePresentation(
            accountID: "acct-1",
            messageID: "msg-aged",
            folderID: "INBOX",
            sender: "Acme",
            content: .code("555666"),
            timeout: 60,
            receivedAt: receivedDate
        ))
        // Two minutes later (11 minutes after receipt), copy must fail closed.
        currentNow = receivedDate.addingTimeInterval(660)
        let copied = await presenter.handleCopyCodeAction(
            route: NotificationMailRoute(accountID: "acct-1", folderID: "INBOX", messageID: "msg-aged")
        )
        #expect(!copied)
        #expect(pasteboard.written.isEmpty)
    }

    @Test("cold-launch delivered provenance persists non-secret message identity and expires after 10 minutes")
    func coldLaunchDeliveredProvenancePersistsWithoutSecrets() async throws {
        let suiteName = "SignInProvenance-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var currentNow = baseDate
        let scheduler1 = MockSignInNotificationScheduler()
        let presenter1 = SignInCodeNotificationPresenter(
            scheduler: scheduler1,
            pasteboard: RecordingSignInPasteboard(),
            settings: { SignInCodeSettings() },
            now: { currentNow },
            provenanceDefaults: defaults
        )
        presenter1.present(SignInCodePresentation(
            accountID: "acct-gmail",
            messageID: "msg-cold-1",
            folderID: "INBOX",
            sender: "SecretSenderName",
            content: .code("918273"),
            timeout: 60,
            receivedAt: baseDate
        ))
        await presenter1.settlePosts()

        // Payload strictly respects ADR-0088's userInfo allowlist (no extra keys, never includes code).
        let posted = try #require(scheduler1.posted.last)
        let allowedKeys: Set<String> = ["accountID", "folderID", "messageID", "signInKind"]
        #expect(Set(posted.payload.userInfo.keys) == allowedKeys)
        // Stored defaults must never contain codes, links, or sender names.
        let rawDump = String(describing: defaults.dictionaryRepresentation())
        #expect(!rawDump.contains("918273"))
        #expect(!rawDump.contains("SecretSenderName"))

        // Fresh presenter (simulating process restart 2 minutes later) still recognizes delivered provenance.
        currentNow = baseDate.addingTimeInterval(120)
        let scheduler2 = MockSignInNotificationScheduler()
        let presenter2 = SignInCodeNotificationPresenter(
            scheduler: scheduler2,
            pasteboard: RecordingSignInPasteboard(),
            settings: { SignInCodeSettings() },
            now: { currentNow },
            provenanceDefaults: defaults
        )
        #expect(presenter2.hasValidDeliveredProvenance(accountID: "acct-gmail", messageID: "msg-cold-1"))
        #expect(!presenter2.hasValidDeliveredProvenance(accountID: "acct-gmail", messageID: "msg-unseen-backfill"))

        // After 10 minutes, provenance expires and relaunch pruneExpired removes the delivered notification by ID.
        currentNow = baseDate.addingTimeInterval(605)
        #expect(!presenter2.hasValidDeliveredProvenance(accountID: "acct-gmail", messageID: "msg-cold-1"))
        presenter2.pruneExpired()
        await Task.yield()
        let expectedNotificationID = SignInCodeNotificationPolicy.notificationIdentifier(
            accountID: "acct-gmail",
            messageID: "msg-cold-1"
        )
        #expect(scheduler2.removedIdentifiers.contains([expectedNotificationID]))
    }

    @Test("delegate buffers cold-launch Copy code and Open link actions until handlers install")
    func delegateBuffersSignInActions() async {
        let delegate = BrevNotificationDelegate()
        let copyRoute = NotificationMailRoute(accountID: "acct-1", folderID: "INBOX", messageID: "msg-cold-copy")
        let linkRoute = NotificationMailRoute(accountID: "acct-1", folderID: "INBOX", messageID: "msg-cold-link")

        final class RouteBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: NotificationMailRoute?
            func set(_ route: NotificationMailRoute) {
                lock.lock()
                value = route
                lock.unlock()
            }

            func get() -> NotificationMailRoute? {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let copyBox = RouteBox()
        let copyHandled: NotificationMailRoute? = await withCheckedContinuation { continuation in
            delegate.handleCopySignInCode(route: copyRoute) {
                continuation.resume(returning: copyBox.get())
            }
            delegate.onCopySignInCode = { received in
                copyBox.set(received)
            }
        }
        #expect(copyHandled == copyRoute)

        let linkBox = RouteBox()
        let linkHandled: NotificationMailRoute? = await withCheckedContinuation { continuation in
            delegate.handleOpenSignInLink(route: linkRoute) {
                continuation.resume(returning: linkBox.get())
            }
            delegate.onOpenSignInLink = { received in
                linkBox.set(received)
            }
        }
        #expect(linkHandled == linkRoute)
    }

    @Test("iOS sign-in notification copy has Norwegian catalog entries")
    func norwegianCatalogEntriesExist() throws {
        let strings = try LocalizationCatalogTestSupport.loadCatalogStrings()
        for key in [
            "Copy code",
            "Open link",
            "Sign-in code",
            "Sign-in link",
            "Sign-in code arrived",
            "Sign-in link arrived",
            "Open sign-in link?",
            "This sign-in link opens %@ in your browser.",
            "Sign-in link from %@ opens %@ in your browser."
        ] {
            let entry = try #require(strings[key] as? [String: Any], "Missing catalog key: \(key)")
            let nb = (entry["localizations"] as? [String: Any])?["nb"] as? [String: Any]
            let unit = nb?["stringUnit"] as? [String: Any]
            #expect((unit?["value"] as? String)?.isEmpty == false, "Missing nb translation for: \(key)")
        }
    }
}
