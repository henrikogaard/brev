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
@testable import BrevGmail
import Foundation
import Testing

@Suite("Gmail drafts changed in another app")
struct GmailDraftConflictTests {
    private static let newer = "<p>Written on the phone</p>"

    /// A draft that Brev saved and lists.
    private static func savedDraft(_ backend: GmailAPIBackend, html: String = "<p>First</p>") async throws -> Draft {
        let draft = try await backend.save(draft: Draft(
            id: "local", to: [.init(email: "to@example.org")], subject: "Draft", htmlBody: html
        ))
        try await backend.refresh(folder: TestMailbox.drafts)
        return draft
    }

    /// Ends the session and counts how often the user was told about a separate draft.
    private static func notices(in events: AsyncStream<MailEvent>, after backend: GmailAPIBackend) async -> Int {
        await backend.disconnect()
        var count = 0
        for await event in events where event == .draftKeptSeparately {
            count += 1
        }
        return count
    }

    // MARK: Opening

    @Test("a draft continued in another app opens with that text and its files", arguments: [false, true], [false, true])
    func opensNewerText(isListed: Bool, isRestarted: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        let draft = try await Self.savedDraft(backend)
        let remoteID = try #require(draft.remoteID)
        let oldRow = try #require(try await mailbox.rows(backend).first)
        await mailbox.server.editElsewhere(draftID: remoteID, subject: "Møte", html: Self.newer, file: "phone.txt")
        if isListed { try await backend.refresh(folder: TestMailbox.drafts) }
        if isRestarted {
            await backend.disconnect()
            backend = try await mailbox.connect()
        }
        let events = backend.subscribeToChanges()

        // The row can still be the one from before the change.
        let rowID = isListed || isRestarted ? try #require(try await mailbox.rows(backend).first).id : oldRow.id
        var opened = try #require(try await mailbox.open(rowID, backend: backend))
        #expect(opened.htmlBody == Self.newer)
        #expect(opened.subject == "Møte")
        #expect(opened.to == [.init(name: "Maya", email: "maya@example.org")])
        #expect(opened.remoteID == remoteID)
        let files = try await backend.localDraftAttachments(for: opened)
        #expect(files.map(\.filename) == ["phone.txt"])
        #expect(files.map(\.data) == [Data("phone.txt".utf8)])
        #expect(try await mailbox.rows(backend).count == 1)
        #expect(await backend.unsyncedChangeCount() == 0)

        // It is an ordinary draft from here on.
        opened.htmlBody += "<p>And on the Mac</p>"
        let saved = try await backend.save(draft: opened)
        #expect(saved.remoteID == remoteID)
        let stored = await mailbox.server.drafts
        #expect(stored.count == 1)
        #expect(stored[remoteID]?.raw.contains("And on the Mac") == true)
        #expect(stored[remoteID]?.raw.contains("phone.txt") == true)
        // Nothing the user typed in Brev was replaced, so there is nothing to tell.
        #expect(await Self.notices(in: events, after: backend) == 0)
    }

    @Test("a draft continued in another app opens with the sender chosen there", arguments: [
        ("Team@example.com", "team@example.com"), ("primary@example.com", nil), ("unknown@example.com", "sales@example.com")
    ])
    func opensNewerSender(from sender: String, expected: String?) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let addresses = [
            GmailSendAs(sendAsEmail: "sales@example.com", verificationStatus: "accepted"),
            GmailSendAs(sendAsEmail: "primary@example.com", isPrimary: true)
        ]
        await mailbox.server.setSendAs(addresses)
        let backend = try await mailbox.connect(grantedScopes: ["https://www.googleapis.com/auth/gmail.settings.basic"])
        let draft = try await backend.save(draft: Draft(
            id: "local", identityID: "sales@example.com", to: [.init(email: "to@example.org")], subject: "Draft"
        ))
        let remoteID = try #require(draft.remoteID)
        // The other address is newer than the list Brev has.
        await mailbox.server.setSendAs(addresses + [
            GmailSendAs(sendAsEmail: "team@example.com", verificationStatus: "accepted")
        ])
        await mailbox.server.editElsewhere(draftID: remoteID, from: sender, html: Self.newer)
        try await backend.refresh(folder: TestMailbox.drafts)

        let row = try #require(try await mailbox.rows(backend).first)
        let opened = try #require(try await mailbox.open(row.id, backend: backend))

        #expect(opened.htmlBody == Self.newer)
        #expect(opened.identityID == expected)
        _ = try await backend.send(draft: opened)
        #expect(await mailbox.server.sent.count == 1)
        await backend.disconnect()
    }

    @Test("without an answer from Gmail, a draft opens with the text on this device")
    func opensOffline() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let draft = try await Self.savedDraft(backend)
        await mailbox.server.setOffline(true)
        let row = try #require(try await mailbox.rows(backend).first)
        #expect(try await backend.draft(for: row.id) == draft)
        await backend.disconnect()
    }

    @Test("looking a draft up by its own ID asks Gmail nothing")
    func localLookupsStayLocal() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let draft = try await Self.savedDraft(backend)
        await mailbox.server.forgetRequests()
        #expect(try await backend.draft(for: "local") == draft)
        #expect(try await backend.draft(for: #require(draft.remoteID)) == draft)
        #expect(await mailbox.server.draftRequests.isEmpty)
        await backend.disconnect()
    }

    @Test("a row with text typed on top of an older version opens the other version and keeps both", arguments: [false, true])
    func opensBesideUnsavedText(syncs: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        let remoteID = try #require(draft.remoteID)
        let oldRow = try #require(try await mailbox.rows(backend).first)
        await mailbox.server.setOffline(true)
        draft.htmlBody = "<p>Typed offline</p>"
        _ = try? await backend.save(draft: draft)
        await mailbox.server.setOffline(false)
        await mailbox.server.editElsewhere(draftID: remoteID, html: Self.newer)
        let events = backend.subscribeToChanges()

        if syncs { try await backend.refresh(folder: TestMailbox.drafts) }
        let rowID = syncs ? try #require(try await mailbox.rows(backend).first { !$0.isOnlyOnThisDevice }).id : oldRow.id
        #expect(try await mailbox.open(rowID, backend: backend)?.htmlBody == Self.newer)
        try await backend.refresh(folder: TestMailbox.drafts)
        let rows = try await mailbox.rows(backend)
        #expect(rows.count == 2)
        #expect(rows.filter(\.isOnlyOnThisDevice).map(\.id) == ["local"])
        #expect(try await mailbox.open("local", backend: backend)?.htmlBody == "<p>Typed offline</p>")
        #expect(await backend.unsyncedChangeCount() == 1)
        #expect(await Self.notices(in: events, after: backend) == 1)
    }

    // MARK: Saving

    @Test("text typed on top of an older version is saved as a separate draft, and the user is told once")
    func savesSeparately() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        let remoteID = try #require(draft.remoteID)
        await mailbox.server.editElsewhere(draftID: remoteID, html: Self.newer)
        let events = backend.subscribeToChanges()

        draft.htmlBody = "<p>Typed in the open window</p>"
        let saved = try await backend.save(draft: draft)
        let separateID = try #require(saved.remoteID)
        #expect(separateID != remoteID)
        // The window can miss the answer and save again with the old ID.
        draft.htmlBody = "<p>Typed later</p>"
        #expect(try await backend.save(draft: draft).remoteID == separateID)
        let stored = await mailbox.server.drafts
        #expect(stored.count == 2)
        #expect(stored[remoteID]?.raw.contains("Written on the phone") == true)
        #expect(stored[separateID]?.raw.contains("Typed later") == true)
        #expect(await backend.unsyncedChangeCount() == 0)
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(try await mailbox.rows(backend).count == 2)
        #expect(await Self.notices(in: events, after: backend) == 1)
    }

    @Test("when the separate draft cannot be created, the text is a draft on this device")
    func separateDraftStaysOnDevice() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        try await mailbox.server.editElsewhere(draftID: #require(draft.remoteID), html: Self.newer)
        await mailbox.server.failCreates(true)
        draft.htmlBody = "<p>Typed in the open window</p>"
        await #expect(throws: GmailAPIError.httpFailure(statusCode: 500)) { _ = try await backend.save(draft: draft) }
        #expect(await backend.keepsLocalCopy(of: draft))
        #expect(await backend.unsyncedChangeCount() == 1)
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(try await mailbox.rows(backend).count == 2)

        await mailbox.server.failCreates(false)
        _ = try await backend.save(draft: draft)
        #expect(await mailbox.server.drafts.count == 2)
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
    }

    @Test("a window that still shows the replaced text saves it separately", arguments: [false, true])
    func olderWindow(finishesNewerDraft: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var older = try await Self.savedDraft(backend)
        let remoteID = try #require(older.remoteID)
        await mailbox.server.editElsewhere(draftID: remoteID, html: Self.newer)
        try await backend.refresh(folder: TestMailbox.drafts)
        let row = try #require(try await mailbox.rows(backend).first)
        let opened = try #require(try await mailbox.open(row.id, backend: backend))
        if finishesNewerDraft {
            try await backend.discard(draftID: opened.id, confirmedRemoteID: opened.remoteID, sourceID: mailbox.source)
        }

        older.htmlBody = "<p>Typed in the older window</p>"
        let saved = try await backend.save(draft: older)
        #expect(saved.remoteID != remoteID)
        let stored = await mailbox.server.drafts
        #expect(stored.count == (finishesNewerDraft ? 1 : 2))
        #expect(stored[saved.remoteID ?? ""]?.raw.contains("Typed in the older window") == true)
        #expect(stored[remoteID]?.raw.contains("Written on the phone") == (finishesNewerDraft ? nil : true))
        await backend.disconnect()
    }

    @Test("a save whose answer was lost is not taken for a change in another app", arguments: [false, true])
    func recognizesOwnText(isRestarted: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        let file = try await backend.uploadAttachment(
            draftID: "local", data: Data([1, 2, 3]), filename: "note.txt", mimeType: "text/plain"
        )
        var draft = try await backend.save(draft: Draft(
            id: "local", to: [.init(name: "Bjørn", email: "To@example.org")], bcc: [.init(email: "bcc@example.org")],
            subject: "Møte", htmlBody: "<p>Først &amp; fremst</p>\r\n<p>= 1</p>", attachmentIDs: [file]
        ))
        draft.htmlBody += "<p>Second</p>"
        await mailbox.server.loseNextAnswer()
        await #expect(throws: GmailAPIError.ambiguousDraftWriteOutcome) { _ = try await backend.save(draft: draft) }
        // Later attempts never reach Gmail.
        await mailbox.server.setOffline(true)
        draft.htmlBody += "<p>Third</p>"
        _ = try? await backend.save(draft: draft)
        await mailbox.server.setOffline(false)
        if isRestarted {
            await backend.disconnect()
            backend = try await mailbox.connect()
        }
        let events = backend.subscribeToChanges()
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(try await mailbox.rows(backend).count == 1)
        #expect(await backend.unsyncedChangeCount() == 1)
        #expect(try await backend.save(draft: draft).remoteID == draft.remoteID)
        #expect(await mailbox.server.drafts.count == 1)
        #expect(await mailbox.server.drafts[draft.remoteID ?? ""]?.raw.contains("Third") == true)
        #expect(await Self.notices(in: events, after: backend) == 0)
    }

    @Test("an unchanged save looks at the version and writes nothing")
    func unchangedSave() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let draft = try await Self.savedDraft(backend)
        await mailbox.server.forgetRequests()
        #expect(try await backend.save(draft: draft) == draft)
        #expect(await mailbox.server.draftRequests == ["get"])
        // Gmail has this text, so a missing network is no reason to fail.
        await mailbox.server.setOffline(true)
        #expect(try await backend.save(draft: draft) == draft)
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
    }

    @Test("a save with nothing new leaves the version from another app alone")
    func unchangedSaveAfterEditElsewhere() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        let remoteID = try #require(draft.remoteID)
        let events = backend.subscribeToChanges()
        await mailbox.server.editElsewhere(draftID: remoteID, html: Self.newer)
        #expect(try await backend.save(draft: draft) == draft)
        #expect(await mailbox.server.drafts.count == 1)
        #expect(await mailbox.server.drafts[remoteID]?.raw.contains("Written on the phone") == true)
        #expect(await backend.unsyncedChangeCount() == 0)
        // Only text typed after that needs a draft of its own.
        draft.htmlBody = "<p>Typed on the Mac</p>"
        #expect(try await backend.save(draft: draft).remoteID != remoteID)
        #expect(await mailbox.server.drafts.count == 2)
        #expect(await Self.notices(in: events, after: backend) == 1)
    }

    @Test("after lost answers, Drafts has one row and it opens the newest text", arguments: [false, true])
    func oneRowAfterLostAnswers(losesAgain: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        draft.htmlBody = "<p>Second</p>"
        await mailbox.server.loseNextAnswer()
        await #expect(throws: GmailAPIError.ambiguousDraftWriteOutcome) { _ = try await backend.save(draft: draft) }
        draft.htmlBody = "<p>Third</p>"
        if losesAgain {
            await mailbox.server.loseNextAnswer()
            await #expect(throws: GmailAPIError.ambiguousDraftWriteOutcome) { _ = try await backend.save(draft: draft) }
        } else {
            _ = try await backend.save(draft: draft)
        }
        for syncsFirst in [false, true] {
            if syncsFirst { try await backend.refresh(folder: TestMailbox.drafts) }
            let rows = try await mailbox.rows(backend)
            #expect(rows.count == 1)
            #expect(try await mailbox.open(#require(rows.first?.id), backend: backend)?.htmlBody == "<p>Third</p>")
        }
        #expect(await mailbox.server.drafts.count == 1)
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
    }

    @Test("a failed version check stores the text and writes nothing over the draft in Gmail")
    func failedCheckStoresText() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        await mailbox.server.setOffline(true)
        await mailbox.server.forgetRequests()
        draft.htmlBody = "<p>Typed offline</p>"
        await #expect(throws: GmailAPIError.transportFailure) { _ = try await backend.save(draft: draft) }
        #expect(await mailbox.server.draftRequests == ["get"])
        #expect(try await backend.draft(for: "local")?.htmlBody == "<p>Typed offline</p>")
        #expect(await backend.unsyncedChangeCount() == 1)
        await backend.disconnect()
    }

    // MARK: Drafts stored by 0.3.0

    /// Stores a draft the way 0.3.0 did: without its version, and with nothing about an edit that failed.
    private static func storeAsEarlierBuild(_ draft: Draft, in mailbox: TestMailbox) async throws {
        try await mailbox.store.setStagedDraft(GmailStagedDraft(draft: draft), accountID: TestMailbox.account.id)
    }

    @Test("a draft stored by 0.3.0 opens with the newest text", arguments: [
        "same", "newer elsewhere", "failed edit", "failed edit to Doe, John"
    ])
    func earlierBuild(_ gmailText: String) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        var saved = try await Self.savedDraft(backend)
        if gmailText.hasSuffix("Doe, John") {
            saved.to = [.init(name: "Doe, John", email: "to@example.org")]
            saved = try await backend.save(draft: saved)
        }
        let remoteID = try #require(saved.remoteID)
        await backend.disconnect()
        var stored = saved
        if gmailText.hasPrefix("failed edit") { stored.htmlBody = "<p>Never reached Gmail</p>" }
        let isNewer = gmailText == "newer elsewhere"
        if isNewer { await mailbox.server.editElsewhere(draftID: remoteID, html: Self.newer) }
        try await Self.storeAsEarlierBuild(stored, in: mailbox)

        backend = try await mailbox.connect()
        let events = backend.subscribeToChanges()
        let row = try #require(try await mailbox.rows(backend).first)
        var opened = try #require(try await mailbox.open(row.id, backend: backend))
        #expect(opened.htmlBody == (isNewer ? Self.newer : stored.htmlBody))
        #expect(try await mailbox.rows(backend).filter(\.isOnlyOnThisDevice).count == (isNewer ? 1 : 0))
        #expect(try await backend.draft(for: "local")?.htmlBody == stored.htmlBody)
        opened.htmlBody += "<p>More</p>"
        #expect(try await backend.save(draft: opened).remoteID == remoteID)
        #expect(await mailbox.server.drafts.count == 1)
        #expect(await mailbox.server.drafts[remoteID]?.raw.contains("More") == true)
        // Only another version needs an explanation.
        #expect(await Self.notices(in: events, after: backend) == (isNewer ? 1 : 0))
    }

    @Test("a scheduled message that 0.3.0 stored takes its own older draft along", arguments: [
        "due", "due, renamed by Gmail", "sent elsewhere", "canceled", "opened"
    ])
    func earlierBuildSchedule(_ step: String) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        draft.htmlBody = "<p>First and the last words</p>"
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        await backend.disconnect()
        try await Self.storeAsEarlierBuild(draft, in: mailbox)
        let remoteID = try #require(draft.remoteID)
        if step.hasSuffix("renamed by Gmail") {
            let raw = try #require(await mailbox.server.drafts[remoteID]?.raw)
            await mailbox.server.editElsewhere(
                draftID: remoteID,
                raw: raw.replacingOccurrences(of: "<brev-local@", with: "<CAF1@")
            )
        }

        backend = try await mailbox.connect()
        let events = backend.subscribeToChanges()
        if step == "sent elsewhere" {
            await mailbox.server.removeElsewhere(draftID: remoteID, sends: true)
            try await backend.refresh(folder: TestMailbox.drafts)
            try await backend.rescheduleSend(id: "local", for: .distantPast)
            await backend.deliverDueScheduledSends()
            // The user is asked to look in Sent first.
            #expect(await mailbox.server.sent.count == 1)
            #expect(backend.pendingScheduledSends().map(\.state) == [.needsReview])
        } else if step.hasPrefix("due") {
            try await backend.rescheduleSend(id: "local", for: .distantPast)
            await backend.deliverDueScheduledSends()
            #expect(await mailbox.server.sent.map { $0.contains("the last words") } == [true])
            #expect(await mailbox.server.drafts.isEmpty)
            try await backend.refresh(folder: TestMailbox.drafts)
            #expect(try await mailbox.rows(backend).isEmpty)
        } else {
            if step == "canceled" { _ = try await backend.cancelScheduledSend(id: "local") }
            let row = try #require(try await mailbox.rows(backend).first)
            #expect(try await mailbox.open(row.id, backend: backend)?.htmlBody == draft.htmlBody)
            #expect(try await mailbox.rows(backend).count == 1)
        }
        #expect(await Self.notices(in: events, after: backend) == 0)
    }

    @Test("a scheduled message that 0.3.0 stored leaves text from another app", arguments: [false, true])
    func earlierBuildScheduleChangedElsewhere(isSigned: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        draft.scheduledFor = Date().addingTimeInterval(3600)
        if isSigned { draft.securityMode = .sign }
        _ = try await backend.send(draft: draft)
        await backend.disconnect()
        try await Self.storeAsEarlierBuild(draft, in: mailbox)
        try await mailbox.server.editElsewhere(draftID: #require(draft.remoteID), html: Self.newer)

        backend = try await mailbox.connect()
        try await backend.rescheduleSend(id: "local", for: .distantPast)
        await backend.deliverDueScheduledSends()
        #expect(await mailbox.server.sent.map { $0.contains("First") } == [true])
        #expect(await mailbox.server.drafts.values.map { $0.raw.contains("Written on the phone") } == [true])
        await backend.disconnect()
    }

    @Test("after opening a draft that 0.3.0 stored, a failed edit keeps one row")
    func earlierBuildOneRow() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        let saved = try await Self.savedDraft(backend)
        await backend.disconnect()
        try await Self.storeAsEarlierBuild(saved, in: mailbox)

        backend = try await mailbox.connect()
        let row = try #require(try await mailbox.rows(backend).first)
        var opened = try #require(try await mailbox.open(row.id, backend: backend))
        await mailbox.server.setOffline(true)
        opened.htmlBody = "<p>Typed offline</p>"
        _ = try? await backend.save(draft: opened)
        let rows = try await mailbox.rows(backend)
        #expect(rows.map(\.id) == [row.id])
        #expect(try await mailbox.open(row.id, backend: backend)?.htmlBody == "<p>Typed offline</p>")
        await backend.disconnect()
    }

    // MARK: Sending and discarding

    @Test(
        "a send stops once when the draft was changed in another app",
        arguments: [OutboundMessageSecurityMode.none, .sign], [false, true]
    )
    func sendStopsOnce(_ mode: OutboundMessageSecurityMode, isEdited: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        let remoteID = try #require(draft.remoteID)
        draft.securityMode = mode
        if isEdited { draft.htmlBody = "<p>Typed in the open window</p>" }
        await mailbox.server.editElsewhere(draftID: remoteID, html: Self.newer)

        let error = await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: draft) }
        #expect(error?.localizedDescription.contains("changed in another app") == true)
        #expect(await mailbox.server.sent.isEmpty)
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(try await mailbox.rows(backend).count == 2)
        #expect(await backend.unsyncedChangeCount() == 1)

        _ = try await backend.send(draft: draft)
        #expect(await mailbox.server.sent.count == 1)
        #expect(await mailbox.server.drafts[remoteID]?.raw.contains("Written on the phone") == true)
        #expect(await backend.unsyncedChangeCount() == 0)
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(try await mailbox.rows(backend).count == 1)
        await backend.disconnect()
    }

    @Test(
        "a discard never deletes text from another app, and the next one removes only what Brev shows",
        arguments: [false, true]
    )
    func discardStopsOnce(isEdited: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        let remoteID = try #require(draft.remoteID)
        if isEdited {
            await mailbox.server.setOffline(true)
            draft.htmlBody = "<p>Typed offline</p>"
            _ = try? await backend.save(draft: draft)
            await mailbox.server.setOffline(false)
        }
        await mailbox.server.editElsewhere(draftID: remoteID, html: Self.newer)

        let error = await #expect(throws: MailBackendError.self) {
            try await backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: mailbox.source)
        }
        #expect(error?.localizedDescription.contains("Discard again") == true)
        #expect(try await backend.draft(for: "local")?.htmlBody == draft.htmlBody)
        try await backend.discard(draftID: "local", confirmedRemoteID: remoteID, sourceID: mailbox.source)
        #expect(try await backend.draft(for: "local") == nil)
        #expect(await mailbox.server.drafts[remoteID]?.raw.contains("Written on the phone") == true)
        #expect(await backend.unsyncedChangeCount() == 0)
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(try await mailbox.rows(backend).count == 1)
        await backend.disconnect()
    }

    @Test("a message that could not be sent stays in Drafts when its Gmail draft was removed elsewhere", arguments: [false, true])
    func failedSendAfterRemoval(sends: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let draft = try await Self.savedDraft(backend)
        await mailbox.server.removeElsewhere(draftID: draft.remoteID ?? "", sends: sends)
        await mailbox.server.setOffline(true)
        await #expect(throws: GmailAPIError.transportFailure) { _ = try await backend.send(draft: draft) }
        await mailbox.server.setOffline(false)
        try await backend.refresh(folder: TestMailbox.drafts)
        let rows = try await mailbox.rows(backend)
        #expect(rows.map(\.id) == ["local"])
        #expect(rows.first?.isOnlyOnThisDevice == true)
        #expect(await backend.unsyncedChangeCount() == 1)
        // The removed draft may have been sent.
        let error = await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: draft) }
        #expect(error?.localizedDescription.contains("Check Sent") == true)
        _ = try await backend.send(draft: draft)
        #expect(await mailbox.server.sent.count == (sends ? 2 : 1))
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
    }

    @Test(
        "a message that may already have been sent stops the next send once, also after a restart",
        arguments: [OutboundMessageSecurityMode.none, .sign], [false, true]
    )
    func unconfirmedSendStopsOnce(_ mode: OutboundMessageSecurityMode, isSaved: Bool) async throws {
        for (isRestarted, isScheduled) in [(false, false), (true, false), (false, true), (true, true)] {
            // A send from a Gmail draft uses that draft up. Brev looks for it when a schedule is due, not before.
            if isScheduled, isSaved, mode == .none { continue }
            let mailbox = try TestMailbox()
            defer { mailbox.remove() }
            var backend = try await mailbox.connect()
            var draft = Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Draft", htmlBody: "<p>First</p>")
            if isSaved { draft = try await Self.savedDraft(backend) }
            draft.securityMode = mode
            await mailbox.server.loseNextAnswer()
            await #expect(throws: GmailAPIError.ambiguousSendOutcome) { _ = try await backend.send(draft: draft) }
            if isRestarted {
                await backend.disconnect()
                backend = try await mailbox.connect()
            }
            try await backend.refresh(folder: TestMailbox.drafts)

            if isScheduled { draft.scheduledFor = Date().addingTimeInterval(3600) }
            let error = await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: draft) }
            #expect(error?.localizedDescription.contains("Check Sent") == true)
            #expect(await mailbox.server.sent.count == 1)
            #expect(backend.pendingScheduledSends().isEmpty)
            #expect(try await mailbox.rows(backend).count == 1)
            _ = try await backend.send(draft: draft)
            #expect(await mailbox.server.sent.count == (isScheduled ? 1 : 2))
            #expect(backend.pendingScheduledSends().count == (isScheduled ? 1 : 0))
            await backend.disconnect()
        }
    }

    @Test("a message that Brev quit in the middle of sending stops the next send once", arguments: [
        OutboundMessageSecurityMode.none, .sign
    ])
    func quitWhileSending(_ mode: OutboundMessageSecurityMode) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let beforeQuit = try await mailbox.connect()
        await mailbox.server.holdNextSend()
        let draft = Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Draft", securityMode: mode)
        let unfinished = Task { try await beforeQuit.send(draft: draft) }
        try await mailbox.server.waitForSend()

        // The next launch has only what was stored.
        let backend = try await mailbox.connect()
        #expect(try await mailbox.rows(backend).map(\.id) == ["local"])
        let opened = try #require(try await mailbox.open("local", backend: backend))
        let error = await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: opened) }
        #expect(error?.localizedDescription.contains("Check Sent") == true)
        #expect(await mailbox.server.sent.count == 1)
        await mailbox.server.releaseSend()
        _ = try await unfinished.value
        await beforeQuit.disconnect()
        await backend.disconnect()
    }

    @Test("a message that was certainly not sent can be sent again at once", arguments: [
        OutboundMessageSecurityMode.none, .sign
    ], [false, true])
    func refusedSendRepeats(_ mode: OutboundMessageSecurityMode, isRestarted: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        let draft = Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Draft", securityMode: mode)
        await mailbox.server.setOffline(true)
        await #expect(throws: GmailAPIError.transportFailure) { _ = try await backend.send(draft: draft) }
        await mailbox.server.setOffline(false)
        if isRestarted {
            await backend.disconnect()
            backend = try await mailbox.connect()
        }
        _ = try await backend.send(draft: draft)
        #expect(await mailbox.server.sent.count == 1)
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
    }

    @Test("a message that was stopped before it left can be sent again at once")
    func stoppedSendRepeats() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let draft = Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Draft")
        await mailbox.server.stopNextSend()
        let stopped = Task { try await backend.send(draft: draft) }
        await #expect(throws: CancellationError.self) { _ = try await stopped.value }
        #expect(stopped.isCancelled)
        _ = try await backend.send(draft: draft)
        #expect(await mailbox.server.sent.count == 1)
        await backend.disconnect()
    }

    @Test("saving a message that may already have been sent keeps the warning")
    func unconfirmedSendSurvivesSave() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Draft", htmlBody: "<p>First</p>")
        await mailbox.server.loseNextAnswer()
        await #expect(throws: GmailAPIError.ambiguousSendOutcome) { _ = try await backend.send(draft: draft) }
        draft.htmlBody = "<p>Second</p>"
        draft = try await backend.save(draft: draft)
        draft.htmlBody = "<p>Third</p>"
        draft = try await backend.save(draft: draft)

        let error = await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: draft) }
        #expect(error?.localizedDescription.contains("Check Sent") == true)
        #expect(await mailbox.server.sent.count == 1)
        _ = try await backend.send(draft: draft)
        #expect(await mailbox.server.sent.count == 2)
        await backend.disconnect()
    }

    @Test("a window that still shows a message that may have been sent stops once after its draft was removed elsewhere")
    func unconfirmedSendSurvivesRemoval() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Draft", htmlBody: "<p>First</p>")
        await mailbox.server.loseNextAnswer()
        await #expect(throws: GmailAPIError.ambiguousSendOutcome) { _ = try await backend.send(draft: draft) }
        draft = try await backend.save(draft: draft)
        try await backend.refresh(folder: TestMailbox.drafts)
        await mailbox.server.removeElsewhere(draftID: draft.remoteID ?? "", sends: false)
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(try await backend.draft(for: "local") == nil)

        let error = await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: draft) }
        #expect(error?.localizedDescription.contains("Check Sent") == true)
        _ = try await backend.send(draft: draft)
        #expect(await mailbox.server.sent.count == 2)
        await backend.disconnect()
    }

    @Test("deleting the row of a message that could not be sent removes its text")
    func deleteAfterFailedSend() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let draft = try await Self.savedDraft(backend)
        await mailbox.server.setOffline(true)
        await #expect(throws: GmailAPIError.transportFailure) { _ = try await backend.send(draft: draft) }
        await mailbox.server.setOffline(false)
        try await Removal.fromBrevsList.apply(to: draft, backend: backend, mailbox: mailbox)
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(try await mailbox.rows(backend).isEmpty)
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
    }

    @Test("a scheduled message goes out on time and leaves the version from another app", arguments: [false, true])
    func scheduledKeepsOtherVersion(syncs: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        let remoteID = try #require(draft.remoteID)
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        await mailbox.server.editElsewhere(draftID: remoteID, html: Self.newer)
        if syncs { try await backend.refresh(folder: TestMailbox.drafts) }

        try await backend.rescheduleSend(id: "local", for: .distantPast)
        await backend.deliverDueScheduledSends()
        #expect(backend.pendingScheduledSends().isEmpty)
        #expect(await mailbox.server.sent.map { $0.contains("First") } == [true])
        #expect(await mailbox.server.drafts[remoteID]?.raw.contains("Written on the phone") == true)
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(try await mailbox.rows(backend).count == 1)
        await backend.disconnect()
    }

    // MARK: Scheduled messages whose Gmail draft is gone

    @Test("a canceled schedule is a draft again after its Gmail draft was removed", arguments: Removal.allCases, [false, true])
    func cancelAfterRemoval(_ removal: Removal, syncsFirst: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        try await removal.apply(to: draft, backend: backend, mailbox: mailbox)
        if syncsFirst { try await backend.refresh(folder: TestMailbox.drafts) }

        _ = try #require(try await backend.cancelScheduledSend(id: "local"))
        for isRestarted in [false, true] {
            if isRestarted {
                await backend.disconnect()
                backend = try await mailbox.connect()
            }
            try await backend.refresh(folder: TestMailbox.drafts)
            let rows = try await mailbox.rows(backend)
            #expect(rows.map(\.id) == ["local"])
            #expect(rows.first?.isOnlyOnThisDevice == true)
            #expect(try await mailbox.open("local", backend: backend)?.htmlBody == "<p>First</p>")
            #expect(await backend.unsyncedChangeCount() == 1)
        }
        await backend.disconnect()
    }

    @Test(
        "a schedule canceled offline is found after the next sync, whatever happened to its Gmail draft",
        arguments: ["unchanged", "changed", "deleted", "sent"]
    )
    func cancelOffline(_ gmailDraft: String) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        let remoteID = try #require(draft.remoteID)
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        switch gmailDraft {
        case "changed": await mailbox.server.editElsewhere(draftID: remoteID, html: Self.newer)
        case "deleted", "sent": await mailbox.server.removeElsewhere(draftID: remoteID, sends: gmailDraft == "sent")
        default: break
        }
        await mailbox.server.setOffline(true)
        #expect(try await backend.cancelScheduledSend(id: "local")?.htmlBody == "<p>First</p>")
        #expect(backend.pendingScheduledSends().isEmpty)
        await mailbox.server.setOffline(false)
        try await backend.refresh(folder: TestMailbox.drafts)

        var texts: [String] = []
        for row in try await mailbox.rows(backend) {
            try await texts.append(mailbox.open(row.id, backend: backend)?.htmlBody ?? "nothing")
        }
        #expect(texts.sorted() == ["<p>First</p>"] + (gmailDraft == "changed" ? [Self.newer] : []))
        #expect(await backend.unsyncedChangeCount() == (gmailDraft == "unchanged" ? 0 : 1))
        await backend.disconnect()
    }

    @Test("a canceled schedule whose Gmail draft is unchanged is an ordinary draft")
    func cancelKeepsServerDraft() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        #expect(try await backend.cancelScheduledSend(id: "local")?.remoteID == draft.remoteID)
        #expect(await backend.unsyncedChangeCount() == 0)
        #expect(try await mailbox.rows(backend).map(\.isOnlyOnThisDevice) == [false])
        await backend.disconnect()
    }

    @Test("a scheduled message goes out on time after its leftover draft was deleted in Brev", arguments: [false, true])
    func deliversAfterDeletedLeftover(isRestarted: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        try await Removal.fromBrevsList.apply(to: draft, backend: backend, mailbox: mailbox)
        if isRestarted {
            await backend.disconnect()
            backend = try await mailbox.connect()
        }
        try await backend.rescheduleSend(id: "local", for: .distantPast)
        await backend.deliverDueScheduledSends()
        #expect(await mailbox.server.sent.count == 1)
        #expect(backend.pendingScheduledSends().isEmpty)
        await backend.disconnect()
    }

    @Test("a disconnect while a due message is being checked leaves it waiting")
    func disconnectDuringCheck() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        try await backend.rescheduleSend(id: "local", for: .distantPast)
        await mailbox.server.holdLookups()
        let delivery = Task { [backend] in await backend.deliverDueScheduledSends() }
        try await mailbox.server.waitForLookup()
        await backend.disconnect()
        await mailbox.server.releaseLookups()
        await delivery.value
        #expect(await mailbox.server.sent.isEmpty)
        #expect(try await mailbox.store.scheduledSends(accountID: TestMailbox.account.id).map(\.state) == [.waiting])

        backend = try await mailbox.connect()
        await backend.deliverDueScheduledSends()
        #expect(await mailbox.server.sent.count == 1)
        #expect(backend.pendingScheduledSends().isEmpty)
        await backend.disconnect()
    }

    @Test("text typed after scheduling is listed when no Gmail draft holds it", arguments: ["changed", "deleted"])
    func listsEditOfScheduled(_ gmailDraft: String) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        let remoteID = try #require(draft.remoteID)
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        // The message still has a row in Drafts, and the user continues there.
        let row = try #require(try await mailbox.rows(backend).first)
        var opened = try #require(try await mailbox.open(row.id, backend: backend))
        opened.htmlBody = "<p>Typed later</p>"
        await mailbox.server.setOffline(true)
        await #expect(throws: GmailAPIError.transportFailure) { _ = try await backend.save(draft: opened) }
        await mailbox.server.setOffline(false)
        if gmailDraft == "changed" {
            await mailbox.server.editElsewhere(draftID: remoteID, html: Self.newer)
        } else {
            await mailbox.server.removeElsewhere(draftID: remoteID, sends: false)
        }
        let events = backend.subscribeToChanges()
        try await backend.refresh(folder: TestMailbox.drafts)

        func localTexts() async throws -> [String] {
            let rows = try await mailbox.rows(backend).filter(\.isOnlyOnThisDevice)
            var texts: [String] = []
            for row in rows {
                try await texts.append(mailbox.open(row.id, backend: backend)?.htmlBody ?? "nothing")
            }
            return texts
        }
        #expect(try await localTexts() == ["<p>Typed later</p>"])
        #expect(backend.pendingScheduledSends().count == 1)

        // Deleting it takes only what was typed later, and undo brings that back.
        let undo = try #require(try await backend.moveWithUndo(
            messageIDs: ["local"], from: TestMailbox.drafts, to: TestMailbox.trash, sourceID: mailbox.source
        ))
        #expect(try await localTexts().isEmpty)
        #expect(backend.pendingScheduledSends().count == 1)
        if gmailDraft == "deleted" { _ = try await backend.cancelScheduledSend(id: "local") }
        _ = try await undo.restore()
        #expect(try await localTexts() == ["<p>Typed later</p>"])

        if gmailDraft == "changed" {
            try await backend.rescheduleSend(id: "local", for: .distantPast)
            await backend.deliverDueScheduledSends()
            #expect(await mailbox.server.sent.map { $0.contains("First") } == [true])
            #expect(try await localTexts() == ["<p>Typed later</p>"])
        }
        #expect(await Self.notices(in: events, after: backend) == (gmailDraft == "changed" ? 1 : 0))
    }

    @Test("a later edit that Gmail has goes with its Gmail draft and leaves the scheduled message", arguments: [
        "deleted", "deleted elsewhere", "changed elsewhere"
    ])
    func savedEditOfScheduled(_ gmailDraft: String) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        let remoteID = try #require(draft.remoteID)
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        let row = try #require(try await mailbox.rows(backend).first)
        var opened = try #require(try await mailbox.open(row.id, backend: backend))
        opened.htmlBody = "<p>Typed later</p>"
        _ = try await backend.save(draft: opened)

        let events = backend.subscribeToChanges()
        switch gmailDraft {
        case "deleted":
            let edited = try #require(try await mailbox.rows(backend).first)
            try await backend.move(messageIDs: [edited.id], to: TestMailbox.trash)
        case "deleted elsewhere": await mailbox.server.removeElsewhere(draftID: remoteID, sends: false)
        default: await mailbox.server.editElsewhere(draftID: remoteID, html: Self.newer)
        }
        try await backend.refresh(folder: TestMailbox.drafts)
        let rows = try await mailbox.rows(backend)
        #expect(rows.filter(\.isOnlyOnThisDevice).isEmpty)
        #expect(rows.count == (gmailDraft == "changed elsewhere" ? 1 : 0))

        try await backend.rescheduleSend(id: "local", for: .distantPast)
        await backend.deliverDueScheduledSends()
        if gmailDraft == "deleted elsewhere" {
            // That draft may have been sent, so the message first waits for review.
            #expect(backend.pendingScheduledSends().map(\.state) == [.needsReview])
            try await backend.retryReviewedScheduledSend(id: "local", for: .distantPast)
            await backend.deliverDueScheduledSends()
        }
        #expect(await mailbox.server.sent.map { $0.contains("First") } == [true])
        #expect(await backend.unsyncedChangeCount() == 0)
        #expect(await Self.notices(in: events, after: backend) == 0)
    }

    @Test("a later edit of a scheduled message that 0.3.0 stored stays, because it may never have reached Gmail")
    func earlierEditOfScheduled() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let first = try await mailbox.connect()
        var draft = try await Self.savedDraft(first)
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await first.send(draft: draft)
        await first.disconnect()
        draft.htmlBody = "<p>Typed later</p>"
        try await mailbox.store.setStagedDraft(GmailStagedDraft(draft: draft), accountID: TestMailbox.account.id)
        try await mailbox.server.removeElsewhere(draftID: #require(draft.remoteID), sends: false)

        let backend = try await mailbox.connect()
        let rows = try await mailbox.rows(backend)
        #expect(rows.map(\.id) == ["local"])
        #expect(try await mailbox.open("local", backend: backend)?.htmlBody == "<p>Typed later</p>")
        await backend.disconnect()
    }

    @Test("a message that could not be scheduled stays in Drafts when its Gmail draft was removed elsewhere")
    func failedScheduleAfterRemoval() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let first = try await Self.savedDraft(backend)
        try await mailbox.server.removeElsewhere(draftID: #require(first.remoteID), sends: true)
        // The first Gmail draft may have been sent, and the second is removed before Brev hears about it.
        var draft = try await backend.save(draft: first)
        try await mailbox.server.trashElsewhere(draftID: #require(draft.remoteID))
        draft.scheduledFor = Date().addingTimeInterval(3600)
        let scheduled = draft
        await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: scheduled) }
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(try await mailbox.rows(backend).map(\.id) == ["local"])
        #expect(await backend.unsyncedChangeCount() == 1)
        await backend.disconnect()
    }

    @Test("a delete without a network leaves a draft that was saved after it, not one that was only opened", arguments: [
        false, true
    ])
    func opensAfterQueuedDelete(saves: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let draft = try await Self.savedDraft(backend)
        try await mailbox.server.editElsewhere(draftID: #require(draft.remoteID), html: Self.newer)
        try await backend.refresh(folder: TestMailbox.drafts)
        let row = try #require(try await mailbox.rows(backend).first)
        await mailbox.server.setOffline(true)
        try await backend.move(messageIDs: [row.id], to: TestMailbox.trash)
        await mailbox.server.setOffline(false)
        let opened = try #require(try await mailbox.open(row.id, backend: backend))
        #expect(opened.htmlBody == Self.newer)
        if saves { _ = try await backend.save(draft: opened) }
        await backend.replayOfflineMutations()
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(try await mailbox.rows(backend).map(\.id) == (saves ? [opened.id] : []))
        #expect(await backend.unsyncedChangeCount() == (saves ? 1 : 0))
        await backend.disconnect()
    }

    @Test("a delete that waited for a network leaves a message that was canceled after it", arguments: [false, true])
    func cancelAfterQueuedDelete(cancelsOffline: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        let row = try #require(try await mailbox.rows(backend).first)
        await mailbox.server.setOffline(true)
        try await backend.move(messageIDs: [row.id], to: TestMailbox.trash)
        #expect(await mailbox.queue.pending().count == 1)
        if !cancelsOffline { await mailbox.server.setOffline(false) }
        _ = try await backend.cancelScheduledSend(id: "local")
        await mailbox.server.setOffline(false)
        await backend.replayOfflineMutations()
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(await mailbox.server.isInTrash(row.id))
        let rows = try await mailbox.rows(backend)
        #expect(rows.map(\.id) == ["local"])
        #expect(try await mailbox.open("local", backend: backend)?.htmlBody == "<p>First</p>")
        #expect(await backend.unsyncedChangeCount() == 1)
        await backend.disconnect()
    }

    @Test("a draft that was deleted twice, first without a network, stays deleted")
    func deletesTwice() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let draft = try await Self.savedDraft(backend)
        let row = try #require(try await mailbox.rows(backend).first)
        await mailbox.server.setOffline(true)
        try await backend.move(messageIDs: [row.id], to: TestMailbox.trash)
        await mailbox.server.setOffline(false)
        // Its window is still open and saves once more, which keeps the draft. Then the user deletes it again.
        _ = try await backend.save(draft: draft)
        try await backend.move(messageIDs: [row.id], to: TestMailbox.trash)
        await backend.replayOfflineMutations()
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(try await mailbox.rows(backend).isEmpty)
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
    }

    // MARK: Listing and locking

    @Test("a failed edit is found offline before the next sync", arguments: [1, 2], [false, true])
    func findsFailedEditBeforeSync(saves: Int, isRestarted: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        var draft = try await backend.save(draft: Draft(id: "local", subject: "First", htmlBody: "<p>1</p>"))
        if saves == 2 {
            try await backend.refresh(folder: TestMailbox.drafts)
            draft.subject = "Second"
            draft = try await backend.save(draft: draft)
        }
        await mailbox.server.setOffline(true)
        draft.htmlBody = "<p>Newest</p>"
        _ = try? await backend.save(draft: draft)
        if isRestarted {
            await backend.disconnect()
            backend = try await mailbox.connect()
        }
        let rows = try await mailbox.rows(backend)
        #expect(rows.count == 1)
        #expect(rows.first?.subject == (saves == 2 ? "Second" : "First"))
        #expect(try await mailbox.open(#require(rows.first).id, backend: backend)?.htmlBody == "<p>Newest</p>")
        #expect(await backend.unsyncedChangeCount() == 1)
        await backend.disconnect()
    }

    @Test("Drafts follows each save, discard and send without a sync")
    func listsWithoutSync() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await backend.save(draft: Draft(
            id: "local", to: [.init(name: "Bjørn, A.", email: "to@example.org")], subject: "Møte", htmlBody: "<p>1</p>"
        ))
        let first = try #require(try await mailbox.rows(backend).first)
        #expect(first.subject == "Møte")
        #expect(first.to.map(\.email) == ["to@example.org"])
        draft.subject = "Second"
        draft = try await backend.save(draft: draft)
        #expect(try await mailbox.rows(backend).map(\.subject) == ["Second"])
        _ = try await backend.send(draft: draft)
        #expect(try await mailbox.rows(backend).isEmpty)
        let other = try await backend.save(draft: Draft(id: "other", subject: "Other"))
        try await backend.discard(draftID: "other", confirmedRemoteID: other.remoteID, sourceID: mailbox.source)
        #expect(try await mailbox.rows(backend).isEmpty)
        await backend.disconnect()
    }

    @Test("a sync that waits for Gmail does not stop a save from storing the text")
    func syncDoesNotBlockSave() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        await mailbox.server.setOffline(true)
        draft.htmlBody = "<p>Second</p>"
        _ = try? await backend.save(draft: draft)
        await mailbox.server.setOffline(false)
        try await mailbox.server.editElsewhere(draftID: #require(draft.remoteID), html: Self.newer)
        await mailbox.server.holdLookups()
        let sync = Task { try? await backend.refresh(folder: TestMailbox.drafts) }
        try await mailbox.server.waitForLookup()

        let third = Draft(id: "local", remoteID: draft.remoteID, to: draft.to, subject: "Draft", htmlBody: "<p>Third</p>")
        let save = Task { try await backend.save(draft: third) }
        // The save waits for its own lookup, so the text must already be here. A refused save never gets there.
        for _ in 0 ..< 500 where await mailbox.server.lookupCount < 2 {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(try await backend.draft(for: "local")?.htmlBody == "<p>Third</p>")
        await mailbox.server.releaseLookups()
        await sync.value
        let saved = try await save.value
        #expect(saved.htmlBody == "<p>Third</p>")
        #expect(await mailbox.server.drafts.count == 2)
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
    }

    // MARK: Files and undo

    @Test("after its row was deleted, an open draft names the missing file and works once it is staged again")
    func stagesFileAgain() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        await mailbox.server.setOffline(true)
        var draft = try await mailbox.stageOffline(id: "local", backend: backend)
        let missing = try #require(draft.attachmentIDs.first)
        _ = try await backend.moveWithUndo(
            messageIDs: ["local"], from: TestMailbox.drafts, to: TestMailbox.trash, sourceID: mailbox.source
        )
        await mailbox.server.setOffline(false)
        draft.htmlBody = "<p>Still writing</p>"
        // ComposeView stages the file again when the error names it.
        for sends in [false, true] {
            let error = await #expect(throws: MailBackendError.self) {
                if sends { _ = try await backend.send(draft: draft) } else { _ = try await backend.save(draft: draft) }
            }
            guard case .notFound(id: missing) = error else {
                Issue.record("The error does not name the file: \(String(describing: error))")
                continue
            }
        }
        draft.attachmentIDs = try await [backend.uploadAttachment(
            draftID: "local", data: Data([7]), filename: "file.bin", mimeType: "application/octet-stream"
        )]
        draft = try await backend.save(draft: draft)
        _ = try await backend.send(draft: draft)
        #expect(await mailbox.server.sent.map { $0.contains("Still writing") && $0.contains("file.bin") } == [true])
        await backend.disconnect()
    }

    @Test("a file staged under the Gmail ID can be saved after the row was deleted in Brev")
    func fileUnderDeletedDraft() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await Self.savedDraft(backend)
        draft.attachmentIDs = try await [backend.uploadAttachment(
            draftID: #require(draft.remoteID), data: Data([1]), filename: "late.txt", mimeType: "text/plain"
        )]
        // 0.3.0 left the file with this owner.
        try await mailbox.store.setStagedDraft(
            GmailStagedDraft(draft: draft, messageID: mailbox.rows(backend).first?.id), accountID: TestMailbox.account.id
        )
        try await Removal.fromBrevsList.apply(to: draft, backend: backend, mailbox: mailbox)
        draft.htmlBody = "<p>Written afterwards</p>"
        let saved = try await backend.save(draft: draft)
        let raw = await mailbox.server.drafts[saved.remoteID ?? ""]?.raw
        #expect(raw?.contains("Written afterwards") == true)
        #expect(raw?.contains("late.txt") == true)
        _ = try await backend.send(draft: saved)
        #expect(await mailbox.server.sent.count == 1)
        await backend.disconnect()
    }

    @Test("undo of a mixed delete takes back the change that waits for a network", arguments: [false, true])
    func undoMixedDelete(isReplayed: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        _ = try await backend.save(draft: Draft(id: "server", subject: "On the server"))
        try await backend.refresh(folder: TestMailbox.drafts)
        await mailbox.server.setOffline(true)
        _ = try await mailbox.stageOffline(id: "local", backend: backend)
        let ids = try await mailbox.rows(backend).map(\.id)
        let undo = try #require(try await backend.moveWithUndo(
            messageIDs: ids, from: TestMailbox.drafts, to: TestMailbox.trash, sourceID: mailbox.source
        ))
        #expect(await mailbox.queue.pending().count == 1)
        if isReplayed {
            await mailbox.server.setOffline(false)
            await backend.replayOfflineMutations()
            #expect(try await mailbox.rows(backend).isEmpty)
        }
        #expect(try await Set(undo.restore().keys) == Set(ids))
        #expect(await mailbox.queue.pending().isEmpty)
        await mailbox.server.setOffline(false)
        await backend.replayOfflineMutations()
        #expect(try await backend.draft(for: "local") != nil)
        let serverRow = try #require(ids.first { $0 != "local" })
        #expect(await !mailbox.server.isInTrash(serverRow))
        await backend.disconnect()
    }
}
