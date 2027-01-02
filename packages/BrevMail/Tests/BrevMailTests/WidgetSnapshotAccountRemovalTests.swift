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
import BrevWidgets
import Foundation
import Testing

@Suite("Widget snapshot after account removal")
@MainActor
struct WidgetSnapshotAccountRemovalTests {
    /// Two signed-in accounts whose newest mail is already in the snapshot file.
    @MainActor
    private final class Fixture {
        let directory: URL
        let publisher: WidgetSnapshotPublisher
        let store: WidgetSnapshotStore
        let session: AppSession
        let backends: [MockBackend]

        init(accounts: [String], subject: String? = nil) async throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("brev-widget-removal-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = WidgetSnapshotStore(directory: directory)
            publisher = WidgetSnapshotPublisher(store: store)
            backends = accounts.map { WidgetSnapshotAccountRemovalTests.backend(named: $0, subject: subject) }
            for backend in backends {
                try await backend.connect()
            }
            let failure = Failure()
            self.failure = failure
            let records = backends.map(\.account)
            let restorable = backends
            session = AppSession(
                backend: backends.first,
                accountStore: InMemoryAccountStore(accounts: records, current: records.first),
                tokenStore: EmptyTokenStore(),
                restoreCoordinator: { account in
                    restorable.first { $0.account.id == account.id }.map { .init(backend: $0, account: account) }
                },
                signOutCoordinator: { _ in if failure.isOn { throw MailBackendError.notConnected } },
                aiProviderAssignmentCleanup: { _ in },
                widgetSnapshotPublisher: publisher
            )
            await publish()
        }

        private let failure: Failure

        func failSignOut() { failure.isOn = true }

        /// What the mailbox window sends, including when it still holds removed accounts.
        func publish() async {
            let sections = backends.map(WidgetSnapshotAccountRemovalTests.section(for:))
            var settings = NotificationSettings.defaults
            settings.showPreviews = true
            settings.badgeEnabled = true
            settings.badgePolicy = .inboxUnread
            await publisher.publish(
                folders: sections[0].folders, sourceSections: sections, backends: backends, settings: settings
            )
        }

        /// Raw file text, so a leftover in any field is found.
        var file: String {
            let url = directory.appendingPathComponent(WidgetSnapshotStore.fileName)
            return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    @MainActor
    private final class Failure { var isOn = false }

    private struct EmptyTokenStore: TokenStore {
        func token(for _: String) async -> Token? { nil }
        func setToken(_: Token, for _: String) async throws {}
        func clearToken(for _: String) async {}
    }

    private static let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox, unreadCount: 2, totalCount: 1)

    private static func backend(named name: String, subject: String?) -> MockBackend {
        let account = BrevAccount(id: "imap:\(name)", displayName: name, emailAddress: "\(name)@example.test")
        let header = MessageHeader(
            id: "INBOX:\(name)", threadID: "t-\(name)", folderID: "INBOX",
            from: Correspondent(name: "Sender-\(name)", email: "sender@\(name).example"),
            subject: subject ?? "Subject-\(name)", snippet: "", date: Date(timeIntervalSince1970: 1_800_000_000)
        )
        return MockBackend(account: account, folders: [inbox], messagesByFolder: ["INBOX": [header]])
    }

    private static func section(for backend: MockBackend) -> MailSourceSection {
        let account = backend.account
        return MailSourceSection(
            id: MailSourceID(accountID: account.id, mailboxID: account.id),
            account: account,
            mailbox: Mailbox(id: account.id, email: account.emailAddress, displayName: account.displayName),
            folders: [inbox]
        )
    }

    @Test("removing the last account leaves no sender or subject in the snapshot")
    func lastAccount() async throws {
        let fixture = try await Fixture(accounts: ["work"])
        #expect(fixture.file.contains("Subject-work"))

        await fixture.session.removeAccount(fixture.backends[0].account)
        #expect(!fixture.file.contains("work"))
        #expect(fixture.store.load() == nil)

        // The window's delayed publish still holds the removed account.
        await fixture.publish()
        #expect(!fixture.file.contains("work"))
    }

    @Test("removing one of several accounts keeps only the others in the snapshot")
    func oneOfSeveralAccounts() async throws {
        let fixture = try await Fixture(accounts: ["work", "home"])
        #expect(fixture.file.contains("Subject-work") && fixture.file.contains("Subject-home"))

        await fixture.session.removeAccount(fixture.backends[0].account)
        #expect(!fixture.file.contains("work"))
        #expect(fixture.store.load()?.previews.map(\.subject) == ["Subject-home"])
        #expect(fixture.store.load()?.totalUnread == 2)

        await fixture.publish()
        #expect(!fixture.file.contains("work"))
    }

    @Test("signing out clears the snapshot even when provider cleanup fails")
    func signOutWithFailedCleanup() async throws {
        let fixture = try await Fixture(accounts: ["work"])
        fixture.failSignOut()
        await fixture.session.signOut(account: fixture.backends[0].account)
        #expect(!fixture.file.contains("work"))
    }

    @Test("a snapshot left by an account removed in an earlier version is cleared at launch")
    func leftoverFromEarlierVersion() async throws {
        let fixture = try await Fixture(accounts: ["work"])
        let session = AppSession(
            accountStore: InMemoryAccountStore(accounts: [], current: nil),
            tokenStore: EmptyTokenStore(),
            restoreCoordinator: { _ in nil },
            widgetSnapshotPublisher: WidgetSnapshotPublisher(store: fixture.store)
        )
        await session.restoreCurrentAccount()
        #expect(fixture.file.isEmpty)
    }

    @Test("a sign-in code in a subject never reaches the widget")
    func signInCode() async throws {
        let fixture = try await Fixture(accounts: ["work"], subject: "Your verification code is 482913")
        #expect(fixture.store.load()?.previews.count == 1)
        #expect(!fixture.file.contains("482913"))
    }

    @Test("an account that is added again returns to the snapshot")
    func addedAgain() async throws {
        let fixture = try await Fixture(accounts: ["work"])
        fixture.failSignOut()
        await fixture.session.signOut(account: fixture.backends[0].account)
        await fixture.session.restoreCurrentAccount()
        await fixture.publish()
        #expect(fixture.file.contains("Subject-work"))
    }
}
