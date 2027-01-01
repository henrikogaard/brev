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

@Suite("Gmail drafts that Gmail lacks")
struct GmailDeviceOnlyDraftTests {
    // MARK: Finding and counting them

    @Test("a draft whose first save failed is listed, opened, counted and later saved once")
    func failedFirstSave() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        let file = try await backend.uploadAttachment(
            draftID: "local", data: Data([1, 2]), filename: "note.txt", mimeType: "text/plain"
        )
        let draft = Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Offline",
                          htmlBody: "<p>Only here</p>", attachmentIDs: [file])
        await mailbox.server.setOffline(true)
        await #expect(throws: GmailAPIError.transportFailure) { _ = try await backend.save(draft: draft) }

        // The same must hold after a restart without a network.
        for isRestarted in [false, true] {
            if isRestarted {
                await backend.disconnect()
                backend = try await mailbox.connect()
            }
            let row = try #require(try await backend.messages(in: TestMailbox.drafts, pageToken: nil).headers.first)
            #expect(row.id == "local")
            #expect(row.isOnlyOnThisDevice)
            #expect(row.subject == "Offline")
            #expect(row.snippet == "Only here")
            #expect(row.hasAttachments)
            let cached = try await backend.cachedMessageHeaders(in: TestMailbox.drafts, sourceID: mailbox.source)
            #expect(cached.map(\.id) == ["local"])
            #expect(await backend.cachedMessageHeader(messageID: "local", folderID: "DRAFT")?.isOnlyOnThisDevice == true)
            #expect(try await backend.draft(for: row.id) == draft)
            #expect(try await backend.body(for: row.id).html == "<p>Only here</p>")
            #expect(await backend.cachedBody(for: row.id, sourceID: nil)?.html == "<p>Only here</p>")
            #expect(await backend.keepsLocalCopy(of: draft))
            #expect(await backend.unsyncedChangeCount() == 1)
        }
        var edited = draft
        edited.htmlBody = "<p>Not stored</p>"
        #expect(await !backend.keepsLocalCopy(of: edited))

        await mailbox.server.setOffline(false)
        let saved = try await backend.save(draft: draft)
        #expect(saved.remoteID != nil)
        let rows = try await backend.messages(in: TestMailbox.drafts, pageToken: nil).headers
        #expect(rows.map(\.subject) == ["Offline"])
        #expect(rows.allSatisfy { !$0.isOnlyOnThisDevice })
        #expect(await backend.unsyncedChangeCount() == 0)
        #expect(await !backend.keepsLocalCopy(of: saved))
        #expect(await mailbox.server.drafts.count == 1)
        await backend.disconnect()
    }

    @Test("a send that fails keeps the newest text", arguments: [false, true])
    func failedSend(isSaved: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Draft")
        if isSaved { draft = try await backend.save(draft: draft) }
        await mailbox.server.setOffline(true)
        draft.htmlBody = "<p>Newest</p>"
        await #expect(throws: GmailAPIError.transportFailure) { _ = try await backend.send(draft: draft) }
        #expect(try await backend.draft(for: "local") == draft)
        #expect(await backend.keepsLocalCopy(of: draft) == !isSaved)
        #expect(await backend.unsyncedChangeCount() == 1)
        await backend.disconnect()
    }

    @Test("a failed edit keeps one row that opens the newest text without a network")
    func failedEdit() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        var draft = try await backend.save(draft: Draft(id: "local", subject: "Saved", htmlBody: "<p>First</p>"))
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(await backend.unsyncedChangeCount() == 0)

        await mailbox.server.setOffline(true)
        draft.htmlBody = "<p>Newest</p>"
        await #expect(throws: GmailAPIError.transportFailure) { _ = try await backend.save(draft: draft) }
        for isRestarted in [false, true] {
            if isRestarted {
                await backend.disconnect()
                backend = try await mailbox.connect()
            }
            let rows = try await backend.messages(in: TestMailbox.drafts, pageToken: nil).headers
            #expect(rows.count == 1)
            let row = try #require(rows.first)
            #expect(!row.isOnlyOnThisDevice)
            #expect(try await backend.draft(for: row.id)?.htmlBody == "<p>Newest</p>")
            // The row in Drafts belongs to the older version on the server.
            #expect(await !backend.keepsLocalCopy(of: draft))
            #expect(await backend.unsyncedChangeCount() == 1)
        }
        await mailbox.server.setOffline(false)
        _ = try await backend.save(draft: draft)
        #expect(await backend.unsyncedChangeCount() == 0)
        #expect(await mailbox.server.drafts.count == 1)
        await backend.disconnect()
    }

    @Test("before Gmail is connected, both the drafts in Gmail and those only on this device are listed")
    func listBeforeConnecting() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        _ = try await backend.save(draft: Draft(id: "saved", subject: "In Gmail"))
        try await backend.refresh(folder: TestMailbox.drafts)
        await mailbox.server.setOffline(true)
        _ = try await mailbox.stageOffline(id: "local", backend: backend)
        #expect(try await backend.messages(in: TestMailbox.drafts, pageToken: nil).headers.count == 2)
        await backend.disconnect()

        let page = try await mailbox.makeBackend().messages(in: TestMailbox.drafts, pageToken: nil)
        #expect(Set(page.headers.map(\.subject)) == ["In Gmail", "Only here"])
        #expect(page.nextPageToken == nil)
    }

    @Test("a scheduled message canceled without a network is a draft on this device")
    func canceledSchedule() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        await mailbox.server.setOffline(true)
        _ = try await backend.send(draft: Draft(
            id: "later", to: [.init(email: "to@example.org")], subject: "Later",
            scheduledFor: Date().addingTimeInterval(3600)
        ))
        // Outbox lists it, so Drafts must not, and it counts once.
        #expect(try await backend.messages(in: TestMailbox.drafts, pageToken: nil).headers.isEmpty)
        #expect(await backend.unsyncedChangeCount() == 1)
        await #expect(throws: (any Error).self) { try await backend.delete(messageIDs: ["later"]) }
        #expect(backend.pendingScheduledSends().map(\.draftID) == ["later"])

        let draft = try #require(try await backend.cancelScheduledSend(id: "later"))
        let rows = try await backend.messages(in: TestMailbox.drafts, pageToken: nil).headers
        #expect(rows.map(\.id) == ["later"])
        #expect(rows.first?.isOnlyOnThisDevice == true)
        #expect(try await backend.draft(for: "later") == draft)
        #expect(await backend.keepsLocalCopy(of: draft))
        #expect(await backend.unsyncedChangeCount() == 1)
        await backend.disconnect()
    }

    @Test("drafts, scheduled messages and queued changes are each counted once")
    func countsEachOnce() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        await mailbox.server.deliver(id: "inbox-1")
        let backend = try await mailbox.connect()
        var draft = try await backend.save(draft: Draft(id: "edited", subject: "Saved"))
        var scheduled = try await backend.save(draft: Draft(
            id: "scheduled", to: [.init(email: "to@example.org")], subject: "Scheduled"
        ))
        await mailbox.server.setOffline(true)
        draft.subject = "Edited"
        _ = try? await backend.save(draft: draft)
        _ = try? await backend.save(draft: Draft(id: "new", subject: "New"))
        scheduled.subject = "Scheduled with edits that Gmail lacks"
        scheduled.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: scheduled)
        try await backend.setRead(false, for: ["inbox-1"])

        #expect(await backend.unsyncedChangeCount() == 4)
        // Settings can ask before the backend has connected.
        #expect(await mailbox.makeBackend().unsyncedChangeCount() == 4)
        await backend.disconnect()
    }

    // MARK: Drafts that are gone from Gmail

    @Test("a save after the Gmail draft is gone keeps the text as a new draft", arguments: Removal.allCases)
    func saveAfterRemoval(_ removal: Removal) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let file = try await backend.uploadAttachment(
            draftID: "local", data: Data([1, 2]), filename: "note.txt", mimeType: "text/plain"
        )
        var draft = try await backend.save(draft: Draft(
            id: "local", to: [.init(email: "to@example.org")], subject: "Draft", attachmentIDs: [file]
        ))
        let oldID = try #require(draft.remoteID)
        try await backend.refresh(folder: TestMailbox.drafts)
        try await removal.apply(to: draft, backend: backend, mailbox: mailbox)

        draft.htmlBody = "<p>Written afterwards</p>"
        if removal == .fromBrevsList {
            // The file left with the row. ComposeView stages it again when the error names it.
            await #expect(throws: MailBackendError.self) { _ = try await backend.save(draft: draft) }
            draft.attachmentIDs = try await [backend.uploadAttachment(
                draftID: "local", data: Data([1, 2]), filename: "note.txt", mimeType: "text/plain"
            )]
        }
        let saved = try await backend.save(draft: draft)
        let newID = try #require(saved.remoteID)
        #expect(newID != oldID)
        let stored = try #require(await mailbox.server.drafts[newID])
        #expect(stored.raw.contains("Written afterwards"))
        #expect(stored.raw.contains("note.txt"))
        #expect(await mailbox.server.drafts.count == 1)
        #expect(await backend.unsyncedChangeCount() == 0)
        #expect(try await backend.draft(for: "local") == saved)

        // A composer that still holds the old ID must not create a third draft.
        #expect(try await backend.save(draft: draft).remoteID == newID)
        #expect(await mailbox.server.drafts.count == 1)

        // It may have been sent elsewhere, so the user is asked to look in Sent first, but only once.
        let sentBefore = await mailbox.server.sent.count
        if removal != .fromBrevsList {
            await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: saved) }
            #expect(await mailbox.server.sent.count == sentBefore)
        }
        _ = try await backend.send(draft: saved)
        #expect(await mailbox.server.sent.count == sentBefore + 1)
        #expect(await mailbox.server.drafts.isEmpty)
        await backend.disconnect()
    }

    @Test("a save without the Gmail ID updates the draft that is already in Gmail")
    func saveWithoutServerID() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let first = try await backend.save(draft: Draft(id: "local", subject: "Draft"))
        // The window was closed or the request was canceled before the answer arrived.
        let second = try await backend.save(draft: Draft(id: "local", subject: "Draft, edited"))
        #expect(second.remoteID == first.remoteID)
        #expect(await mailbox.server.drafts.count == 1)
        await backend.disconnect()
    }

    @Test("files staged under the Gmail ID follow the text when that draft is gone")
    func filesFollowTheText() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await backend.save(draft: Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Draft"))
        let remoteID = try #require(draft.remoteID)
        draft.attachmentIDs = try await [backend.uploadAttachment(
            draftID: remoteID, data: Data([1]), filename: "late.txt", mimeType: "text/plain"
        )]
        await mailbox.server.removeElsewhere(draftID: remoteID, sends: false)
        let saved = try await backend.save(draft: draft)
        #expect(await mailbox.server.drafts[saved.remoteID ?? ""]?.raw.contains("late.txt") == true)
        // The composer still holds the old ID.
        #expect(try await backend.localDraftAttachments(for: draft).first?.data == Data([1]))
        try await backend.discard(draftID: "local", confirmedRemoteID: saved.remoteID, sourceID: nil)
        #expect(try await mailbox.store.attachment(
            accountID: TestMailbox.account.id, attachmentID: draft.attachmentIDs[0]
        ) == nil)
        await backend.disconnect()
    }

    @Test("when the new draft cannot be created either, the text stays on this device")
    func removedDraftStaysOnDevice() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await backend.save(draft: Draft(id: "local", subject: "Draft"))
        try await mailbox.server.removeElsewhere(draftID: #require(draft.remoteID), sends: false)
        await mailbox.server.failCreates(true)
        draft.htmlBody = "<p>Newest</p>"
        await #expect(throws: GmailAPIError.httpFailure(statusCode: 500)) { _ = try await backend.save(draft: draft) }

        let row = try #require(try await backend.messages(in: TestMailbox.drafts, pageToken: nil).headers.first)
        #expect(row.id == "local")
        #expect(row.isOnlyOnThisDevice)
        #expect(await backend.keepsLocalCopy(of: draft))
        #expect(await backend.unsyncedChangeCount() == 1)
        #expect(try await backend.draft(for: row.id)?.htmlBody == "<p>Newest</p>")
        await backend.disconnect()
    }

    @Test("a reply is saved and sent after its conversation is gone")
    func missingConversation() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        await mailbox.server.deliver(id: "parent", threadID: "conversation")
        let backend = try await mailbox.connect()
        var reply = try await backend.save(draft: Draft(
            id: "reply", threadID: "conversation", to: [.init(email: "to@example.org")], subject: "Re: Parent"
        ))
        await mailbox.server.removeConversation("conversation")
        try await mailbox.server.removeElsewhere(draftID: #require(reply.remoteID), sends: false)
        reply.htmlBody = "<p>More</p>"
        // Gmail answers 404 for the draft and then for the conversation of the new one.
        let saved = try await backend.save(draft: reply)
        #expect(await mailbox.server.drafts[saved.remoteID ?? ""]?.raw.contains("More") == true)
        _ = try? await backend.send(draft: saved)
        _ = try await backend.send(draft: saved)
        #expect(await mailbox.server.sent.count == 1)

        _ = try await backend.send(draft: Draft(
            id: "unsaved", threadID: "conversation", to: [.init(email: "to@example.org")], subject: "Re: Parent"
        ))
        #expect(await mailbox.server.sent.count == 2)
        await backend.disconnect()
    }

    @Test("text that Gmail lacks is listed after the Gmail draft is removed", arguments: Removal.allCases)
    func removalKeepsUnsavedText(_ removal: Removal) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await backend.save(draft: Draft(id: "local", subject: "Draft", htmlBody: "<p>First</p>"))
        try await backend.refresh(folder: TestMailbox.drafts)
        await mailbox.server.setOffline(true)
        draft.htmlBody = "<p>Newest</p>"
        _ = try? await backend.save(draft: draft)
        await mailbox.server.setOffline(false)

        try await removal.apply(to: draft, backend: backend, mailbox: mailbox)
        try await backend.refresh(folder: TestMailbox.drafts)
        let rows = try await backend.messages(in: TestMailbox.drafts, pageToken: nil).headers
        #expect(rows.map(\.id) == ["local"])
        #expect(rows.first?.isOnlyOnThisDevice == true)
        #expect(try await backend.draft(for: "local")?.htmlBody == "<p>Newest</p>")
        #expect(await backend.unsyncedChangeCount() == 1)
        await backend.disconnect()
    }

    @Test("a removal while Brev was closed is found when it connects", arguments: [false, true])
    func removalWhileClosed(staysDraftInTrash: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        var draft = try await backend.save(draft: Draft(id: "local", subject: "Draft", htmlBody: "<p>First</p>"))
        await mailbox.server.setOffline(true)
        draft.htmlBody = "<p>Newest</p>"
        _ = try? await backend.save(draft: draft)
        await backend.disconnect()
        await mailbox.server.setOffline(false)
        let remoteID = try #require(draft.remoteID)
        if staysDraftInTrash { await mailbox.server.trashElsewhere(draftID: remoteID, keepsDraft: true) }
        else { await mailbox.server.removeElsewhere(draftID: remoteID, sends: false) }

        backend = try await mailbox.connect()
        let rows = try await backend.messages(in: TestMailbox.drafts, pageToken: nil).headers
        #expect(rows.map(\.id) == ["local"])
        #expect(rows.first?.isOnlyOnThisDevice == true)
        await backend.disconnect()
    }

    // MARK: Sending

    @Test(
        "a draft that was sent elsewhere is not sent again until the user asks a second time",
        arguments: [OutboundMessageSecurityMode.none, .sign]
    )
    func sendAfterSentElsewhere(_ mode: OutboundMessageSecurityMode) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let draft = try await backend.save(draft: Draft(
            id: "local", to: [.init(email: "to@example.org")], subject: "Once", securityMode: mode
        ))
        try await mailbox.server.removeElsewhere(draftID: #require(draft.remoteID), sends: true)
        #expect(await mailbox.server.sent.count == 1)

        let error = await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: draft) }
        #expect(error?.localizedDescription.contains("no longer on the server") == true)
        #expect(await mailbox.server.sent.count == 1)
        // The text is not lost, and the count and the list say where it is.
        #expect(try await backend.draft(for: "local")?.subject == "Once")
        #expect(await backend.unsyncedChangeCount() == 1)

        _ = try await backend.send(draft: draft)
        #expect(await mailbox.server.sent.count == 2)
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
    }

    @Test("an edit saved after Brev sent the draft is kept, and sending it asks first")
    func saveAfterSend() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let draft = try await backend.save(draft: Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Once"))
        _ = try await backend.send(draft: draft)
        #expect(try await backend.draft(for: "local") == nil)

        // Another window still has the draft open.
        let saved = try await backend.save(draft: draft)
        #expect(await mailbox.server.drafts.count == 1)
        await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: saved) }
        #expect(await mailbox.server.sent.count == 1)
        await backend.disconnect()
    }

    @Test("a scheduled message whose draft was sent elsewhere waits for review and then goes out once")
    func scheduledAfterSentElsewhere() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        var draft = try await backend.save(draft: Draft(
            id: "local", to: [.init(email: "to@example.org")], subject: "Once"
        ))
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        try await mailbox.server.removeElsewhere(draftID: #require(draft.remoteID), sends: true)
        try await backend.rescheduleSend(id: "local", for: .distantPast)
        await backend.deliverDueScheduledSends()
        #expect(await mailbox.server.sent.count == 1)
        let held = try #require(backend.pendingScheduledSends().first)
        #expect(held.state == .needsReview)
        #expect(held.lastError?.contains("no longer on the server") == true)

        // The answer survives a restart, so a message the user asked for is not held a second time.
        try await backend.retryReviewedScheduledSend(id: "local", for: Date().addingTimeInterval(3600))
        await backend.disconnect()
        backend = try await mailbox.connect()
        try await backend.rescheduleSend(id: "local", for: .distantPast)
        await backend.deliverDueScheduledSends()
        #expect(await mailbox.server.sent.count == 2)
        #expect(backend.pendingScheduledSends().isEmpty)
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
    }

    @Test("a due message that could not be checked is tried again, not held for review")
    func scheduledCheckFailure() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        var draft = try await backend.save(draft: Draft(
            id: "local", to: [.init(email: "to@example.org")], subject: "Once"
        ))
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        await mailbox.server.setOffline(true)
        try await backend.rescheduleSend(id: "local", for: .distantPast)
        await backend.deliverDueScheduledSends()
        #expect(backend.pendingScheduledSends().first?.state == .waiting)

        await mailbox.server.setOffline(false)
        try await backend.rescheduleSend(id: "local", for: .distantPast)
        await backend.deliverDueScheduledSends()
        #expect(await mailbox.server.sent.count == 1)
        #expect(await mailbox.server.drafts.isEmpty)
        await backend.disconnect()
    }

    @Test("a message that is due while Brev starts without a network is listed and goes out later", arguments: [false, true])
    func scheduledAfterOfflineStart(hasGmailDraft: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        var draft = Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Once")
        if hasGmailDraft { draft = try await backend.save(draft: draft) }
        draft.scheduledFor = Date().addingTimeInterval(3600)
        _ = try await backend.send(draft: draft)
        try await backend.rescheduleSend(id: "local", for: .distantPast)
        await backend.disconnect()

        await mailbox.server.setOffline(true)
        backend = try await mailbox.connect()
        // Nobody asks for the first attempt here, so it shows that Brev looks for due messages by itself.
        let deadline = ContinuousClock.now + .seconds(10)
        while backend.pendingScheduledSends().first?.lastError == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let waiting = try #require(backend.pendingScheduledSends().first)
        #expect(waiting.id == "local")
        #expect(waiting.state == .waiting)
        #expect(waiting.nextAttemptAt != nil)

        await mailbox.server.setOffline(false)
        try await backend.rescheduleSend(id: "local", for: .distantPast)
        await backend.deliverDueScheduledSends()
        #expect(await mailbox.server.sent.count == 1)
        #expect(await mailbox.server.drafts.isEmpty)
        #expect(backend.pendingScheduledSends().isEmpty)
        await backend.disconnect()
    }

    @Test("a message that is due while Google refuses the sign-in goes out at once when it works again", arguments: [false, true])
    func scheduledAfterRefusedSignIn(isNewSignIn: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        var backend = try await mailbox.connect()
        _ = try await backend.send(draft: Draft(id: "local", to: [.init(email: "to@example.org")], subject: "Once",
                                                scheduledFor: Date().addingTimeInterval(3600)))
        try await backend.rescheduleSend(id: "local", for: .distantPast)
        await backend.disconnect()

        await mailbox.server.setSignedOut(true)
        backend = try await mailbox.connect()
        #expect(await backend.syncHealth(for: mailbox.source).state == .authenticationRequired)
        // A failed attempt here would make the message wait longer afterwards.
        await backend.deliverDueScheduledSends()

        await mailbox.server.setSignedOut(false)
        if isNewSignIn {
            await backend.disconnect()
            backend = try await mailbox.connect()
        } else {
            try await backend.refresh(folder: TestMailbox.drafts)
        }
        await backend.deliverDueScheduledSends()
        #expect(await mailbox.server.sent.count == 1)
        await backend.disconnect()
    }

    @Test("other sender addresses are there after a start without a network")
    func sendersAfterOfflineStart() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        await mailbox.server.setSendAs([
            GmailSendAs(sendAsEmail: "primary@example.com", signature: "<p>Primary</p>", isPrimary: true),
            GmailSendAs(sendAsEmail: "sales@example.com", verificationStatus: "accepted")
        ])
        let scopes: Set = ["https://www.googleapis.com/auth/gmail.settings.basic"]
        try await mailbox.connect(grantedScopes: scopes).disconnect()
        await mailbox.server.setOffline(true)
        let backend = try await mailbox.connect(grantedScopes: scopes)
        #expect(!backend.capabilities.contains(.aliases))

        await mailbox.server.setOffline(false)
        try await backend.refresh(folder: TestMailbox.drafts)
        #expect(backend.capabilities.isSuperset(of: [.aliases, .serverSignatures]))
        #expect(try await backend.listAliases().map(\.email) == ["primary@example.com", "sales@example.com"])
        await backend.disconnect()
    }

    // MARK: Cleaning up

    @Test("deleting a device-only row removes its text and files, and undo brings them back", arguments: [false, true])
    func deletesDeviceOnlyRow(undoes: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let onServer = try await backend.save(draft: Draft(id: "server", subject: "On the server"))
        try await backend.refresh(folder: TestMailbox.drafts)
        await mailbox.server.setOffline(true)
        let draft = try await mailbox.stageOffline(id: "local", backend: backend)
        let rows = try await backend.messages(in: TestMailbox.drafts, pageToken: nil).headers
        #expect(rows.count == 2)

        // The server's message goes first, so a failure there leaves the text that exists only here alone.
        await #expect(throws: (any Error).self) { try await backend.delete(messageIDs: rows.map(\.id) + ["unknown"]) }
        #expect(try await backend.draft(for: "local") == draft)

        await mailbox.server.setOffline(false)
        if undoes {
            let undo = try #require(try await backend.moveWithUndo(
                messageIDs: rows.map(\.id), from: TestMailbox.drafts, to: TestMailbox.trash, sourceID: mailbox.source
            ))
            #expect(try await backend.draft(for: "local") == nil)
            #expect(await backend.unsyncedChangeCount() == 0)
            #expect(try await Set(undo.restore().keys) == Set(rows.map(\.id)))
            #expect(try await backend.draft(for: "local") == draft)
            #expect(try await backend.localDraftAttachments(for: draft).first?.data == Data([7]))
            #expect(await backend.unsyncedChangeCount() == 1)
        } else {
            try await backend.delete(messageIDs: rows.map(\.id))
            #expect(try await backend.draft(for: "local") == nil)
            #expect(try await mailbox.store.attachment(
                accountID: TestMailbox.account.id, attachmentID: draft.attachmentIDs[0]
            ) == nil)
            #expect(await backend.unsyncedChangeCount() == 0)
            #expect(try await backend.messages(in: TestMailbox.drafts, pageToken: nil).headers.isEmpty)
        }
        #expect(await mailbox.server.drafts[onServer.remoteID ?? ""] == nil)
        await backend.disconnect()
    }

    @Test("undo keeps newer text that an open window has saved since")
    func undoKeepsNewerText() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        await mailbox.server.setOffline(true)
        var draft = try await mailbox.stageOffline(id: "local", backend: backend)
        let file = try #require(draft.attachmentIDs.first)
        let undo = try #require(try await backend.moveWithUndo(
            messageIDs: ["local"], from: TestMailbox.drafts, to: TestMailbox.trash, sourceID: mailbox.source
        ))
        draft.attachmentIDs = []
        draft.htmlBody = "<p>Newer</p>"
        _ = try? await backend.save(draft: draft)
        _ = try await undo.restore()
        #expect(try await backend.draft(for: "local")?.htmlBody == "<p>Newer</p>")
        #expect(try await mailbox.store.attachment(accountID: TestMailbox.account.id, attachmentID: file) == nil)
        await backend.disconnect()
    }

    @Test("a device-only row cannot be moved or marked, and nothing is queued for it")
    func otherChangesAreRefused() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        await mailbox.server.deliver(id: "inbox-1")
        let backend = try await mailbox.connect()
        await mailbox.server.setOffline(true)
        let draft = try await mailbox.stageOffline(id: "local", backend: backend)
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let changes: [@Sendable () async throws -> Void] = [
            { try await backend.setRead(false, for: ["inbox-1", "local"]) },
            { try await backend.setFlagged(true, for: ["local"]) },
            { try await backend.setJunk(true, for: ["local"]) },
            { try await backend.move(messageIDs: ["local"], to: inbox) },
            { _ = try await backend.moveWithUndo(messageIDs: ["local"], from: TestMailbox.drafts, to: inbox,
                                                 sourceID: mailbox.source) },
            { try await backend.setLabels(["INBOX"], isEnabled: true, for: ["local"], sourceID: nil) }
        ]
        for change in changes {
            let error = await #expect(throws: MailBackendError.self) { try await change() }
            #expect(error?.localizedDescription.contains("only on this device") == true)
        }
        #expect(await mailbox.queue.pending().isEmpty)
        #expect(try await backend.draft(for: "local") == draft)
        await backend.disconnect()
    }

    @Test("discarding or sending a device-only draft removes its row, text and files", arguments: [false, true])
    func finishesDeviceOnlyDraft(sends: Bool) async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        await mailbox.server.setOffline(true)
        let draft = try await mailbox.stageOffline(id: "local", backend: backend)
        let events = backend.subscribeToChanges()
        if sends {
            await mailbox.server.setOffline(false)
            _ = try await backend.send(draft: draft)
        } else {
            // Nothing on the server has to change, so this works without a network.
            try await backend.discard(draftID: "local", confirmedRemoteID: nil, sourceID: mailbox.source)
        }
        #expect(await mailbox.server.sent.count == (sends ? 1 : 0))
        #expect(try await backend.draft(for: "local") == nil)
        #expect(try await mailbox.store.attachment(
            accountID: TestMailbox.account.id, attachmentID: draft.attachmentIDs[0]
        ) == nil)
        #expect(await backend.unsyncedChangeCount() == 0)
        await backend.disconnect()
        var removed: [String] = []
        for await event in events {
            if case .messagesRemoved(folderID: "DRAFT", let ids) = event { removed += ids }
        }
        #expect(removed == ["local"])
    }

    @Test("discard after the Gmail draft was replaced deletes only what is still there")
    func discardAfterRemoval() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        let first = try await backend.save(draft: Draft(id: "local", subject: "Draft"))
        try await mailbox.server.removeElsewhere(draftID: #require(first.remoteID), sends: false)
        let second = try await backend.save(draft: first)
        try await backend.discard(draftID: "local", confirmedRemoteID: second.remoteID, sourceID: mailbox.source)
        #expect(await mailbox.server.drafts.isEmpty)
        #expect(try await backend.draft(for: "local") == nil)
        await backend.disconnect()
    }

    @Test("signing out removes every draft stored on this device")
    func signOutCleansUp() async throws {
        let mailbox = try TestMailbox()
        defer { mailbox.remove() }
        let backend = try await mailbox.connect()
        await mailbox.server.setOffline(true)
        let draft = try await mailbox.stageOffline(id: "local", backend: backend)
        await backend.disconnect()
        try await mailbox.store.removeAccount(accountID: TestMailbox.account.id)
        #expect(try await mailbox.store.draft(accountID: TestMailbox.account.id, draftID: "local") == nil)
        #expect(try await mailbox.store.attachment(
            accountID: TestMailbox.account.id, attachmentID: draft.attachmentIDs[0]
        ) == nil)
        #expect(await mailbox.makeBackend().unsyncedChangeCount() == 0)
    }
}

/// How a Gmail draft disappears while a composer still has it open.
enum Removal: CaseIterable, Sendable {
    case deletedElsewhere, sentElsewhere, fromBrevsList

    func apply(to draft: Draft, backend: GmailAPIBackend, mailbox: TestMailbox) async throws {
        switch self {
        case .deletedElsewhere, .sentElsewhere:
            try await mailbox.server.removeElsewhere(
                draftID: #require(draft.remoteID), sends: self == .sentElsewhere
            )
        case .fromBrevsList:
            let row = try #require(try await backend.messages(in: TestMailbox.drafts, pageToken: nil).headers.first)
            try await backend.delete(messageIDs: [row.id])
        }
    }
}
