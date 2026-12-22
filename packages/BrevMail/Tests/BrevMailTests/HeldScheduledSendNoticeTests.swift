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

@testable import BrevBackend
@testable import BrevMail
import Foundation
import Testing

@Suite("Held scheduled send notice")
struct HeldScheduledSendNoticeTests {
    private static let accountID = "imap-smtp:person@example.org"

    private static func entry(_ id: String, _ state: ScheduledSendState,
                              date: TimeInterval = 700_000_000) -> PendingScheduledSend {
        PendingScheduledSend(draftID: id, scheduledFor: Date(timeIntervalSinceReferenceDate: date), state: state)
    }

    @Test("the notice counts held messages once and returns only for a new one")
    func showsOncePerHeldMessage() throws {
        let suite = "HeldScheduledSendNotice.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func current(_ entries: [PendingScheduledSend], account: String = Self.accountID) -> HeldScheduledSendNotice? {
            .current(entries: entries, accountID: account, defaults: defaults)
        }
        #expect(current([Self.entry("waiting", .waiting), Self.entry("sending", .delivering)]) == nil)

        var entries = [Self.entry("a", .needsReview), Self.entry("b", .needsReview), Self.entry("c", .waiting)]
        let notice = try #require(current(entries))
        #expect(notice.count == 2)
        #expect(notice.message.contains("2"))
        // Until the user reacts, a relaunch must show it again.
        #expect(current(entries) == notice)

        notice.acknowledge(defaults: defaults)
        #expect(current(entries) == nil)
        #expect(current(entries, account: "imap-smtp:other@example.org")?.count == 2)

        entries[2] = Self.entry("c", .needsReview)
        let next = try #require(current(entries))
        #expect(next.count == 3)
        next.acknowledge(defaults: defaults)
        #expect(current(entries) == nil)
        #expect(current([Self.entry("a", .needsReview, date: 700_086_400)])?.count == 1)

        let stored = defaults.persistentDomain(forName: suite).map { "\($0)" } ?? ""
        #expect(!stored.contains("example.org"))
    }

    @Test("the notice yields to problems that block mail and outranks sync progress")
    func chromePriority() throws {
        let suite = "HeldScheduledSendNotice.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let notice = try #require(HeldScheduledSendNotice.current(
            entries: [Self.entry("a", .needsReview)], accountID: Self.accountID, defaults: defaults
        ))
        let progress = MailSyncProgress(completed: 1, total: 4)
        let failure = MailRootStatus(message: "Refresh failed", tone: .danger)
        func resolve(_ status: MailRootStatus?, isOnline: Bool = true) -> MailRootTopChrome? {
            MailRootChromeStatusPolicy.resolve(
                rootStatus: status, isOnline: isOnline, importHealth: nil, folderSyncProgress: progress, heldSends: notice
            )
        }
        #expect(resolve(nil) == .heldSends(notice))
        #expect(resolve(failure) == .rootStatus(failure))
        #expect(resolve(nil, isOnline: false) == .offline)
    }
}
