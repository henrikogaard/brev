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
@testable import BrevBackend
import BrevDesign
@testable import BrevMail
import SwiftUI
import Testing

@Suite("Compose draft preservation")
@MainActor
struct ComposeDraftPreservationTests {
    @Test("actual serializer multiline output restores without rewriting HTML", arguments: [false, true], [false, true])
    func serializedMultilineBody(recovery: Bool, autosave: Bool) async throws {
        let text = "Bold Italic Underline Link\n\nSecond paragraph"
        let authored = NSMutableAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 15)])
        for (word, trait) in [("Bold", NSFontTraitMask.boldFontMask), ("Italic", .italicFontMask)] {
            authored.addAttribute(
                .font,
                value: NSFontManager.shared.convert(NSFont.systemFont(ofSize: 15), toHaveTrait: trait),
                range: (text as NSString).range(of: word)
            )
        }
        authored.addAttribute(.underlineStyle, value: 1, range: (text as NSString).range(of: "Underline"))
        try authored.addAttribute(
            .link,
            value: #require(URL(string: "https://example.invalid/help")),
            range: (text as NSString).range(of: "Link")
        )
        let html = ComposeRichTextHTMLSerializer.html(from: authored)
        #expect(html ==
            "<strong>Bold</strong> <em>Italic</em> <u>Underline</u> <a href=\"https://example.invalid/help\">Link</a><br><br>Second paragraph")
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(id: UUID().uuidString, subject: "Serialized", htmlBody: html))
        let harness = try Harness(backend: backend, original: original, recovery: recovery)
        defer { harness.dispose() }
        try await harness.prepare()
        #expect(harness.editor?.string == text)
        if autosave {
            await harness.mounted?.autoSaveDraftAfterInactivity()
        } else {
            await harness.mounted?.saveDraft()
        }
        #expect(try await backend.draft(for: original.remoteID ?? original.id) == original)
    }

    @Test("hosted existing and recovered drafts retain rich HTML through Save and autosave",
          arguments: [false, true], [false, true])
    func noEditSave(recovery: Bool, autosave: Bool) async throws {
        let backend = MockBackend()
        let html = "<strong>Bold</strong> <em>Italic</em> <u>Underline</u> "
            + "<a href=\"https://example.invalid/help\">Link</a><br>Second paragraph"
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Rich draft",
            htmlBody: html
        ))
        let harness = try Harness(backend: backend, original: original, recovery: recovery)
        defer { harness.dispose() }
        try await harness.prepare()
        let native = try #require(harness.editor)
        #expect(native.isRichText)
        let mounted = try #require(harness.mounted)
        if autosave {
            await mounted.autoSaveDraftAfterInactivity()
        } else {
            await mounted.saveDraft()
        }
        let persisted = try #require(await backend.draft(for: original.remoteID ?? original.id))
        #expect(persisted.htmlBody == html)
        #expect(persisted.id == original.id)
        #expect(persisted.remoteID == original.remoteID)
    }

    @Test("formatted quote lines and blank lines after lists reopen in the hosted editor and save back unchanged",
          arguments: [
              (
                  "Top<br>&gt; first <strong>and</strong> more<br><blockquote>second</blockquote>",
                  "Top\n> first and more\n> second"
              ),
              ("<em>&gt; quoted line</em>", "> quoted line"),
              ("<ul><li>one</li></ul><div><br></div>after", "one\n\nafter")
          ], [false, true])
    func serializerRoundTripFixtures(fixture: (html: String, text: String), autosave: Bool) async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Round trip",
            htmlBody: fixture.html
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let native = try #require(harness.editor)
        #expect(native.string == fixture.text)
        #expect(ComposeRichTextHTMLSerializer.html(from: native.attributedString()) == fixture.html)
        if autosave {
            await harness.mounted?.autoSaveDraftAfterInactivity()
        } else {
            await harness.mounted?.saveDraft()
        }
        #expect(try await backend.draft(for: original.remoteID ?? original.id)?.htmlBody == fixture.html)
    }

    @Test("no-reply opt-in survives existing and crash-recovered draft saves", arguments: [false, true])
    func noReplyRequestSurvivesRestoration(recovery: Bool) async throws {
        let backend = MockBackend()
        let messageID = MIMEMessageBuilder.messageIDHeaderValue(
            draftID: "no-reply-restore",
            fromEmail: "sender@example.invalid"
        )
        let original = try await backend.save(draft: Draft(
            id: "no-reply-restore",
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "No-reply restoration",
            followUpRequest: DraftNoReplyFollowUpRequest(expectedMessageID: messageID)
        ))
        let harness = try Harness(backend: backend, original: original, recovery: recovery)
        defer { harness.dispose() }
        try await harness.prepare()

        await harness.mounted?.saveDraft()

        let persisted = try #require(await backend.draft(for: original.remoteID ?? original.id))
        #expect(persisted.followUpRequest == original.followUpRequest)
    }

    @Test("opted-in server drafts save before Send and retain scheduled content")
    @MainActor
    func optedInServerDraftSavesBeforeSendAndRetainsIntent() async throws {
        let backing = MockBackend()
        let mailbox = try #require(await backing.mailboxes().first)
        let sourceID = backing.sourceID(for: mailbox)
        let draftID = "server-sourced-follow-up"
        let scheduledFor = Date(timeIntervalSince1970: 2_000_000_000)
        // Gmail can open an existing remote draft with no local staging copy.
        let original = Draft(
            id: draftID,
            remoteID: "server-draft-follow-up",
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Server draft",
            htmlBody: "<p>Preserved body</p>",
            scheduledFor: scheduledFor
        )
        #expect(try await backing.draft(for: "server-draft-follow-up", sourceID: sourceID) == nil)
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .stripIntentFromResponse)
        let probe = ComposeDraftSendProbe()
        backing.sendHandler = { draft, sendSourceID in
            let saveAttemptsBeforeSend = await backend.saveAttemptCount()
            await probe.record(
                draft: draft,
                sourceID: sendSourceID,
                saveAttemptsBeforeSend: saveAttemptsBeforeSend
            )
            return SendResult(sentMessageID: "accepted")
        }
        let harness = try Harness(
            backend: backend,
            original: original,
            sourceID: sourceID,
            isServerSourced: true
        )
        defer { harness.dispose() }
        try await harness.prepare()

        let mounted = try #require(harness.mounted)
        #expect(mounted.locksSenderToOriginalSource)
        let draftBeforeOptIn = mounted.currentDraft()
        #expect(draftBeforeOptIn.remoteID == original.remoteID)
        #expect(draftBeforeOptIn.scheduledFor == scheduledFor)
        #expect(draftBeforeOptIn.attachmentIDs == original.attachmentIDs)
        let saveAttemptsBeforeSend = await backend.saveAttemptCount()
        #expect(saveAttemptsBeforeSend == 0)

        let expectedMessageID = MIMEMessageBuilder.messageIDHeaderValue(
            draftID: original.id,
            fromEmail: "sender@example.invalid"
        )
        let expectedRequest = DraftNoReplyFollowUpRequest(expectedMessageID: expectedMessageID)
        mounted.setNoReplyFollowUpEnabled(true)
        let optedInDraft = mounted.currentDraft()
        #expect(optedInDraft.remoteID == original.remoteID)
        #expect(optedInDraft.scheduledFor == scheduledFor)
        #expect(optedInDraft.followUpRequest == expectedRequest)
        await mounted.send(bypassingSendGuard: true)

        let observation = await probe.snapshot()
        let sentDraft = try #require(observation.sentDraft)
        #expect(observation.sourceID == sourceID)
        #expect(observation.saveAttemptsBeforeSend > 0)
        #expect(sentDraft.remoteID == original.remoteID)
        #expect(sentDraft.scheduledFor == scheduledFor)
        #expect(sentDraft.followUpRequest == expectedRequest)
        #expect(sentDraft.htmlBody == original.htmlBody)
        #expect(sentDraft.attachmentIDs == original.attachmentIDs)
        #expect(harness.acceptedSends.count == 1)
    }

    @Test("failed opted-in server-draft save prevents Send and acceptance")
    @MainActor
    func failedOptedInServerDraftSavePreventsSendAndAcceptance() async throws {
        let backing = MockBackend()
        let mailbox = try #require(await backing.mailboxes().first)
        let sourceID = backing.sourceID(for: mailbox)
        let original = try await backing.save(draft: Draft(
            id: "failed-server-draft-save",
            remoteID: "failed-server-draft-save-remote",
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Save must succeed first",
            htmlBody: "<p>Draft content</p>"
        ), sourceID: sourceID)
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .fail)
        let sendAttempts = ComposeSendAttemptCounter()
        backing.sendHandler = { _, _ in
            await sendAttempts.record()
            return SendResult(sentMessageID: "unexpected")
        }
        let harness = try Harness(
            backend: backend,
            original: original,
            sourceID: sourceID,
            isServerSourced: true
        )
        defer { harness.dispose() }
        try await harness.prepare()

        let saveAttemptsBeforeSend = await backend.saveAttemptCount()
        #expect(saveAttemptsBeforeSend == 0)
        let mounted = try #require(harness.mounted)
        mounted.setNoReplyFollowUpEnabled(true)
        await mounted.send(bypassingSendGuard: true)

        let sendAttemptCount = await sendAttempts.count()
        let saveAttemptCount = await backend.saveAttemptCount()
        #expect(saveAttemptCount > 0)
        #expect(sendAttemptCount == 0)
        #expect(harness.acceptedSends.isEmpty)
    }

    @Test("mounted accepted Send invokes the captured callback exactly once")
    @MainActor
    func acceptedSendInvokesCallbackOnce() async throws {
        let backend = MockBackend()
        let mailbox = try #require(await backend.mailboxes().first)
        let sourceID = backend.sourceID(for: mailbox)
        let sendAttempts = ComposeSendAttemptCounter()
        backend.sendHandler = { _, _ in
            await sendAttempts.record()
            return SendResult(sentMessageID: "accepted")
        }
        let original = try await backend.save(draft: Draft(
            id: "accepted-callback",
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Accepted callback",
            followUpRequest: DraftNoReplyFollowUpRequest(expectedMessageID: "<accepted@invalid>")
        ), sourceID: sourceID)
        let harness = try Harness(backend: backend, original: original, sourceID: sourceID)
        defer { harness.dispose() }
        try await harness.prepare()

        await harness.mounted?.send(bypassingSendGuard: true)

        let sendAttemptCount = await sendAttempts.count()
        #expect(sendAttemptCount == 1)
        #expect(harness.acceptedSends.count == 1)
        let acceptedSend = try #require(harness.acceptedSends.first)
        #expect(acceptedSend.0.id == original.id)
        #expect(acceptedSend.2 == sourceID)
        #expect(acceptedSend.3 == ObjectIdentifier(backend))
    }

    @Test("closing a mounted composer without Send never invokes the accepted callback")
    @MainActor
    func cancelDoesNotInvokeAcceptedCallback() async throws {
        let backend = MockBackend()
        let original = Draft(id: "cancelled-callback", to: [Correspondent(email: "recipient@example.invalid")])
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()

        harness.mounted?.close()

        #expect(harness.acceptedSends.isEmpty)
    }

    @Test("queued mounted send invokes the captured callback once")
    @MainActor
    func queuedSendInvokesCallbackOnce() async throws {
        let backend = MockBackend()
        let sendAttempts = ComposeSendAttemptCounter()
        backend.sendHandler = { _, _ in
            await sendAttempts.record()
            return SendResult(sentMessageID: "queued", warnings: [.queuedForRetry])
        }
        let mailbox = try #require(await backend.mailboxes().first)
        let sourceID = backend.sourceID(for: mailbox)
        let original = try await backend.save(draft: Draft(
            id: "queued-callback",
            to: [Correspondent(email: "recipient@example.invalid")]
        ), sourceID: sourceID)
        let harness = try Harness(backend: backend, original: original, sourceID: sourceID)
        defer { harness.dispose() }
        try await harness.prepare()

        await harness.mounted?.send(bypassingSendGuard: true)

        let sendAttemptCount = await sendAttempts.count()
        #expect(sendAttemptCount == 1)
        #expect(harness.acceptedSends.count == 1)
        let acceptedSend = try #require(harness.acceptedSends.first)
        #expect(acceptedSend.1.warnings == [.queuedForRetry])
        #expect(acceptedSend.2 == sourceID)
        #expect(acceptedSend.3 == ObjectIdentifier(backend))
    }

    @Test("failed mounted send never invokes the accepted callback")
    @MainActor
    func failedSendDoesNotInvokeCallback() async throws {
        let backend = MockBackend()
        let sendAttempts = ComposeSendAttemptCounter()
        backend.sendHandler = { _, _ in
            await sendAttempts.record()
            throw MockComposeSendFailure.failed
        }
        let original = try await backend.save(draft: Draft(
            id: "failed-callback",
            to: [Correspondent(email: "recipient@example.invalid")]
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()

        await harness.mounted?.send(bypassingSendGuard: true)

        let sendAttemptCount = await sendAttempts.count()
        #expect(sendAttemptCount == 1)
        #expect(harness.acceptedSends.isEmpty)
    }

    private static let teamSender = ServerAlias(id: "id-2", email: "team@example.invalid", displayName: "Team")

    @Test("expanding Quick Reply keeps the shown alias when the account has a different default")
    func expandedQuickReplyAlias() async throws {
        let primary = ServerAlias(id: "id-1", email: "sender@example.invalid")
        let backend = NormalizingDraftSaveBackend(
            backing: MockBackend(), behavior: .normal, senders: ComposeSenderList([primary, Self.teamSender])
        )
        let message = MessageHeader(
            id: "list", threadID: "thread", folderID: "inbox",
            from: Correspondent(email: "bounce@example.invalid"),
            replyTo: [Correspondent(email: Self.teamSender.email), Correspondent(email: "bob@example.invalid")],
            to: [Correspondent(email: Self.teamSender.email)],
            subject: "Dinner", snippet: "Can you come?", date: .distantPast
        )
        let harness = try Harness(
            backend: backend, prefill: .quickReply(text: "Yes", alias: Self.teamSender, recipients: ["bob@example.invalid"]),
            replyingTo: message
        )
        defer { harness.dispose() }
        await settle(harness)
        let mounted = try #require(harness.mounted)
        #expect(mounted.currentFromEmail == Self.teamSender.email)
        #expect(mounted.currentDraft().identityID == Self.teamSender.id)
        #expect(mounted.currentDraft().to.map(\.email) == ["bob@example.invalid"])
        await mounted.send(bypassingSendGuard: true)
        #expect(harness.acceptedSends.map(\.0.identityID) == [Self.teamSender.id])
    }

    @Test("a message goes out from the address under From when the account can't use its own", arguments: [false, true])
    func sendsFromUsableAddress(isReply: Bool) async throws {
        let backend = NormalizingDraftSaveBackend(
            backing: MockBackend(), behavior: .normal, senders: ComposeSenderList([Self.teamSender])
        )
        let harness = try Harness(
            backend: backend, prefill: isReply ? nil : ComposePrefill(to: ["bob@example.invalid"], subject: "Dinner"),
            replyingTo: isReply ? Self.received(snippet: "Can you come?") : nil
        )
        defer { harness.dispose() }
        await settle(harness)
        let mounted = try #require(harness.mounted)

        #expect(mounted.currentFromEmail == "team@example.invalid")
        #expect(mounted.currentDraft().identityID == "id-2")
        // Brev chose the address, so nobody has edited the message.
        await harness.render { !mounted.isAutoSaveScheduled }
        #expect(!mounted.isAutoSaveScheduled)
        #expect(!mounted.flushedDismissalState().isDirty)

        await mounted.send(bypassingSendGuard: true)

        #expect(mounted.errorMessage == nil)
        #expect(harness.acceptedSends.map(\.0.identityID) == ["id-2"])
    }

    @Test("a message opened before the addresses were known is sent once From shows one that works")
    func showsUsableAddressAfterRefusal() async throws {
        let senders = ComposeSenderList([Self.teamSender], isKnown: false)
        let backend = NormalizingDraftSaveBackend(backing: MockBackend(), behavior: .normal, senders: senders)
        let harness = try Harness(
            backend: backend, prefill: ComposePrefill(to: ["bob@example.invalid"], subject: "Dinner")
        )
        defer { harness.dispose() }
        await settle(harness)
        let mounted = try #require(harness.mounted)
        #expect(mounted.currentFromEmail == "sender@example.invalid")

        await mounted.send(bypassingSendGuard: true)

        #expect(harness.acceptedSends.isEmpty)
        #expect(harness.closeCount == 0)
        #expect(try mounted.errorMessage?.contains(#require(DraftValidationError.senderUnavailable.errorDescription)) == true)
        #expect(mounted.currentFromEmail == "team@example.invalid")

        await mounted.send(bypassingSendGuard: true)

        #expect(harness.acceptedSends.map(\.0.identityID) == ["id-2"])
    }

    @Test("mounted sender switch recomputes the opted-in RFC Message-ID")
    @MainActor
    func senderSwitchRecomputesExpectedMessageID() async throws {
        let backend = MockBackend()
        let mailboxes = try await backend.mailboxes()
        let firstMailbox = try #require(mailboxes.first)
        let secondMailbox = try #require(mailboxes.dropFirst().first)
        let firstSource = backend.sourceID(for: firstMailbox)
        let secondSource = backend.sourceID(for: secondMailbox)
        let options = [
            ComposeSenderOption(sourceID: firstSource, accountID: backend.account.id,
                                displayName: "First", email: firstMailbox.email, subtitle: "First"),
            ComposeSenderOption(sourceID: secondSource, accountID: backend.account.id,
                                displayName: "Second", email: secondMailbox.email, subtitle: "Second")
        ]
        let defaultsName = "ComposeDraftPreservationTests.identity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        var mounted: ComposeView?
        var view = ComposeView(
            backend: backend,
            sourceID: firstSource,
            from: options[0].correspondent,
            senderOptions: options,
            initialSenderOption: options[0],
            prefill: ComposePrefill(subject: "Check ownership"),
            recoveryDefaults: defaults,
            onCompletion: { completion, source in
                updateComposeDraftRecovery(for: completion, accountID: backend.account.id, sourceID: source, defaults: defaults)
            }
        )
        view.inspection = { mounted = $0 }
        let host = NSHostingView(rootView: AnyView(view.brevPreferenceStore(defaults)))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        host.layoutSubtreeIfNeeded()
        defer {
            host.rootView = AnyView(EmptyView())
            defaults.removePersistentDomain(forName: defaultsName)
        }

        let compose = try #require(mounted)
        compose.setNoReplyFollowUpEnabled(true)
        compose.selectSender(options[1])
        let expected = MIMEMessageBuilder.messageIDHeaderValue(
            draftID: compose.currentDraft().id,
            fromEmail: secondMailbox.email
        )

        #expect(compose.currentDraft().followUpRequest?.expectedMessageID == expected)
        func recovery(_ source: MailSourceID) -> ComposeDraftRecoverySnapshot? {
            ComposeDraftRecoveryStore.load(accountID: backend.account.id, sourceID: source, defaults: defaults)
        }
        #expect(!compose.locksSenderToOriginalSource)
        await compose.autoSaveDraftAfterInactivity()
        #expect(compose.locksSenderToOriginalSource)
        #expect(recovery(firstSource) == nil)
        #expect(recovery(secondSource)?.draftID == compose.currentDraft().id)
        await compose.discardDraft()
        #expect(recovery(secondSource) == nil)
        #expect(try await backend.draft(for: compose.currentDraft().id, sourceID: secondSource) == nil)
    }

    @Test("Discard names the editor's own draft and the server copy it opened, saved or not", arguments: [false, true])
    func discardNamesItsOwnDraft(savesFirst: Bool) async throws {
        // The draft exists only on the server, so the editor made up its local ID.
        let backend = NormalizingDraftSaveBackend(backing: MockBackend(), behavior: .refuseDiscard(.notFound(id: "server")))
        let original = Draft(id: "editor", remoteID: "server", subject: "From another device", htmlBody: "Text")
        let harness = try Harness(backend: backend, original: original, isServerSourced: true)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        if savesFirst { await mounted.autoSaveDraftAfterInactivity() }
        let remoteID = try #require(mounted.currentDraft().remoteID)
        await mounted.discardDraft()
        #expect(await backend.recordedDiscards() == ["editor \(remoteID)"])
        #expect(harness.closeCount == 0)
    }

    @Test("a draft counts as open from the moment its composer shows it until the last save finished")
    func openDraftIsRegistered() async throws {
        let backing = MockBackend()
        let original = try await backing.save(draft: Draft(id: UUID().uuidString, subject: "Open", htmlBody: "Text"))
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failSlowly)
        let open = ComposeOpenDrafts()
        #expect(!open.contains(original.id))
        let harness = try Harness(backend: backend, original: original, openDrafts: open)
        await harness.render { open.contains(original.id) }
        #expect(open.contains(original.id))
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        mounted.close()
        harness.dispose()
        // Its dismissal save can still write to the draft.
        #expect(mounted.isDismissalSaveInFlight && open.contains(original.id))
        await harness.render { !open.contains(original.id) }
        #expect(!open.contains(original.id))
    }

    @Test("a refused Discard says why when the account knows, and keeps the message open")
    func refusedDiscardSaysWhy() async throws {
        let reason = "This draft was changed in another app."
        for (error, message) in [
            (MailBackendError.backendSpecific(message: reason), reason),
            (.notFound(id: "server"), "Couldn't discard the draft."),
        ] {
            let backing = MockBackend()
            let original = try await backing.save(draft: Draft(id: UUID().uuidString, subject: "Kept", htmlBody: "Text"))
            let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .refuseDiscard(error))
            let harness = try Harness(backend: backend, original: original)
            defer { harness.dispose() }
            try await harness.prepare()
            let mounted = try #require(harness.mounted)
            await mounted.discardDraft()
            await harness.render { harness.mounted?.currentErrorMessage != nil }
            #expect(harness.mounted?.currentErrorMessage == message)
            #expect(harness.closeCount == 0)
        }
    }

    // MARK: One window per draft

    private static let alreadyOpen = "This draft is already open in another window."

    private func serverID(of draft: Draft, in backend: any MailBackend) -> ComposeOpenDrafts.ServerID? {
        // Without a source ID the composer uses the account's own mailbox.
        let source = MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
        return draft.remoteID.map { ComposeOpenDrafts.ServerID(sourceID: source, remoteID: $0) }
    }

    @Test("a draft that is open in one window is refused in another, and nothing about it changes",
          arguments: [false, true])
    func secondWindowIsRefused(isServerOnly: Bool) async throws {
        let backing = MockBackend()
        let windows = ComposeOpenDrafts()
        var original = Draft(
            id: UUID().uuidString, remoteID: "server-\(UUID().uuidString)", subject: "Offer", htmlBody: "Old"
        )
        if !isServerOnly { original = try await backing.save(draft: original) }
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failFirstSaves(0))
        let first = try Harness(backend: backend, original: original, isServerSourced: isServerOnly, openDrafts: windows)
        defer { first.dispose() }
        try await first.prepare()
        let editor = try #require(first.editor)

        // Each window makes up a local ID for a draft that exists only on the server.
        let again = isServerOnly
            ? Draft(id: UUID().uuidString, remoteID: original.remoteID, subject: "Offer", htmlBody: "Old") : original
        #expect(windows.showHolder(of: again.id, serverID: serverID(of: again, in: backend))
            == ComposeDraftInUseError(isFinishing: false))
        let second = try Harness(backend: backend, original: again, isServerSourced: isServerOnly, openDrafts: windows)
        defer { second.dispose() }
        try await second.prepare()
        #expect(second.editor == nil)
        #expect(second.mounted?.currentErrorMessage == Self.alreadyOpen)
        await second.mounted?.saveDraft()
        await second.mounted?.autoSaveDraftAfterInactivity()
        #expect(second.mounted?.handleMacCloseRequest(.window) == true)
        #expect(second.closeCount == 1)
        #expect(await backend.saveAttemptCount() == 0)
        #expect(await backend.recordedDiscards().isEmpty)

        // The first window still works, and still holds the draft.
        #expect(windows.contains(original.id))
        editor.insertText(" and new", replacementRange: NSRange(location: 3, length: 0))
        await first.render { first.mounted?.flushedDismissalState().isDirty == true }
        await first.mounted?.saveDraft()
        #expect(first.closeCount == 1)
        #expect(try await backing.draft(for: original.id)?.htmlBody == "Old and new")
    }

    @Test("two windows that open a draft at the same moment do not both refuse it")
    func oneOfTwoWindowsGetsTheDraft() async throws {
        let backend = MockBackend()
        let windows = ComposeOpenDrafts()
        let original = try await backend.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: "Old"))
        let first = try Harness(backend: backend, original: original, openDrafts: windows)
        defer { first.dispose() }
        let second = try Harness(backend: backend, original: original, openDrafts: windows)
        defer { second.dispose() }
        try await second.prepare()
        try await first.prepare()
        await first.render { [first, second].contains { $0.editor != nil } }
        #expect([first, second].filter { $0.editor != nil }.count == 1)
        #expect([first, second].compactMap(\.mounted?.currentErrorMessage) == [Self.alreadyOpen])
    }

    @Test("a draft can be opened again as soon as its window is closed, whichever way that happened",
          arguments: ["untouched", "edited", "save", "discard", "send", "teardown"])
    func reopensAfterClose(ending: String) async throws {
        let backend = MockBackend()
        let windows = ComposeOpenDrafts()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString, to: [Correspondent(email: "recipient@example.invalid")], subject: "Offer", htmlBody: "Old"
        ))
        let first = try Harness(backend: backend, original: original, openDrafts: windows)
        try await first.prepare()
        let mounted = try #require(first.mounted)
        if ["edited", "save", "send", "teardown"].contains(ending) {
            first.editor?.insertText(" text", replacementRange: NSRange(location: 3, length: 0))
            await first.render { mounted.flushedDismissalState().isDirty }
        }
        switch ending {
        case "save": await mounted.saveDraft()
        case "discard": await mounted.discardDraft()
        case "send": await mounted.send(bypassingSendGuard: true)
        case "teardown": _ = mounted.handleMacCloseRequest(.teardown)
        default: _ = mounted.handleMacCloseRequest(.window)
        }
        // No layout pass here: on iPhone the sheet is still animating away.
        for _ in 0 ..< 200 where first.closeCount == 0 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(first.closeCount == 1)
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
        #expect(!windows.contains(original.id))
        first.dispose()
        guard let stored = try await backend.draft(for: original.id) else {
            #expect(ending == "discard" || ending == "send")
            return
        }
        let second = try Harness(backend: backend, original: stored, openDrafts: windows)
        defer { second.dispose() }
        try await second.prepare()
        #expect(second.editor?.string == (ending == "untouched" ? "Old" : "Old text"))
    }

    @Test("a window that the system discards without closing its composer does not keep the draft")
    func discardedWindowLetsGo() async throws {
        let backend = MockBackend()
        let windows = ComposeOpenDrafts()
        let original = try await backend.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: "Old"))
        var first: Harness? = try Harness(backend: backend, original: original, openDrafts: windows)
        try await first?.prepare()
        #expect(windows.contains(original.id))
        first = nil
        for _ in 0 ..< 200 where windows.contains(original.id) {
            try? await Task.sleep(for: .milliseconds(5))
        }

        let second = try Harness(backend: backend, original: original, openDrafts: windows)
        defer { second.dispose() }
        try await second.prepare()
        #expect(second.editor?.string == "Old")
    }

    @Test("a window whose close was refused keeps its draft, and one that could not load it does not")
    func refusedCloseKeepsTheDraft() async throws {
        let backing = MockBackend()
        let windows = ComposeOpenDrafts()
        let original = try await backing.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: "Old"))
        let offline = NormalizingDraftSaveBackend(backing: backing, behavior: .fail)
        let harness = try Harness(backend: offline, original: original, openDrafts: windows)
        defer { harness.dispose() }
        try await harness.prepare()
        harness.editor?.insertText(" text", replacementRange: NSRange(location: 3, length: 0))
        await harness.render { harness.mounted?.flushedDismissalState().isDirty == true }
        #expect(harness.mounted?.handleMacCloseRequest(.window) == false)
        await harness.render { harness.mounted?.currentErrorMessage != nil }
        #expect(harness.closeCount == 0)
        #expect(windows.contains(original.id))

        let unreadable = try await backing.save(draft: Draft(
            id: UUID().uuidString, subject: "Unreadable", htmlBody: "<blockquote>Unclosed quote"
        ))
        let refused = try Harness(backend: backing, original: unreadable, openDrafts: windows)
        defer { refused.dispose() }
        try await refused.prepare()
        #expect(refused.editor == nil)
        #expect(!windows.contains(unreadable.id))
    }

    @Test("a draft that got a new server ID is still found, by the new ID and by the one a list may still show")
    func newServerIDIsHeld() async throws {
        let backing = MockBackend()
        let windows = ComposeOpenDrafts()
        let original = try await backing.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: "Old"))
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .newServerIDs)
        let harness = try Harness(backend: backend, original: original, openDrafts: windows)
        defer { harness.dispose() }
        try await harness.prepare()
        await harness.mounted?.autoSaveDraftAfterInactivity()
        let saved = try #require(await backing.draft(for: original.id))
        try #require(saved.remoteID != original.remoteID)
        for draft in [saved, original] {
            #expect(windows.showHolder(of: UUID().uuidString, serverID: serverID(of: draft, in: backend)) != nil)
        }
        let other = MailSourceID(accountID: "another-account", mailboxID: "another-account")
        let sameNumber = try ComposeOpenDrafts.ServerID(sourceID: other, remoteID: #require(saved.remoteID))
        #expect(windows.showHolder(of: UUID().uuidString, serverID: sameNumber) == nil)
    }

    @Test("a draft is taken until the last save or send of a window that is gone has finished",
          arguments: ["close", "save", "send"])
    func finishingWindowKeepsTheDraft(ending: String) async throws {
        let backing = MockBackend()
        let windows = ComposeOpenDrafts()
        let original = try await backing.save(draft: Draft(
            id: UUID().uuidString, to: [Correspondent(email: "recipient@example.invalid")], subject: "Offer", htmlBody: "Old"
        ))
        let gate = ComposeWriteGate()
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failThroughGate(gate))
        let harness = try Harness(backend: backend, original: original, openDrafts: windows)
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        let write = Task {
            switch ending {
            case "save": await mounted.saveDraft()
            case "send": await mounted.send(bypassingSendGuard: true)
            default: mounted.close()
            }
        }
        for _ in 0 ..< 500 where await backend.saveAttemptCount() == 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await backend.saveAttemptCount() == 1)
        harness.dispose()
        await harness.render { mounted.isEditorGone }
        #expect(windows.showHolder(of: original.id, serverID: nil) == ComposeDraftInUseError(isFinishing: true))
        await gate.open()
        await write.value
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
        #expect(!windows.contains(original.id))
    }

    @Test("a new message does not recover a draft that is open in another window, and says nothing about it")
    func openDraftIsNotRecovered() async throws {
        let backend = MockBackend()
        let windows = ComposeOpenDrafts()
        let original = try await backend.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: "Old"))
        let first = try Harness(backend: backend, original: original, openDrafts: windows)
        defer { first.dispose() }
        try await first.prepare()

        let new = try Harness(backend: backend, original: original, recovery: true, openDrafts: windows)
        defer { new.dispose() }
        let hint = try #require(new.storedRecovery)
        try await new.prepare()
        await new.render { new.editor != nil }
        #expect(new.editor?.string == "")
        #expect(new.mounted?.currentRecoveryNotice == nil)
        #expect(new.mounted?.currentErrorMessage == nil)
        #expect(new.mounted?.currentDraft().id != original.id)
        #expect(new.mounted?.handleMacCloseRequest(.window) == true)
        #expect(new.storedRecovery == hint)
        #expect(windows.contains(original.id))
        #expect(try await backend.draft(for: original.id) == original)
    }

    @Test("a draft that a window let go of can be opened in another window")
    func draftLetGoOpensElsewhere() async throws {
        let backend = MockBackend()
        let windows = ComposeOpenDrafts()
        let original = try await backend.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: "Old"))
        let first = try Harness(backend: backend, original: original, openDrafts: windows)
        defer { first.dispose() }
        try await first.prepare()
        let newer = try await saveElsewhere(original, body: "Newer", in: backend)
        await first.mounted?.discardDraft()
        await first.render { first.mounted?.currentErrorMessage != nil }

        let second = try Harness(backend: backend, original: newer, openDrafts: windows)
        defer { second.dispose() }
        try await second.prepare()
        #expect(second.editor?.string == "Newer")
        #expect(try windows.contains(#require(first.mounted?.currentDraft().id)))
    }

    // MARK: Drafts that another mail app changed

    /// Stands for a sync that brought in another mail app's version.
    private func saveElsewhere(_ original: Draft, body: String, in backend: MockBackend) async throws -> Draft {
        var newer = original
        newer.htmlBody = body
        return try await backend.save(draft: newer)
    }

    private func savedDrafts(in backend: MockBackend) async throws -> [MessageHeader] {
        let drafts = try #require(await backend.folders().first { $0.role == .drafts })
        return try await backend.messages(in: drafts, pageToken: nil).headers
    }

    @Test("closing a reopened draft nobody touched never writes it over a newer version",
          arguments: [
              "Old", "<p>Old</p><p>Two</p>", "<strong>Old</strong> <em>text</em><br><ul><li>one</li></ul>",
              "Old<br><blockquote>Earlier</blockquote>",
          ],
          [ComposeMacCloseReason.window, .teardown])
    func untouchedCloseKeepsNewerVersion(html: String, reason: ComposeMacCloseReason) async throws {
        for (refusesDiscard, isServerSourced) in [(false, false), (true, false), (false, true)] {
            let backing = MockBackend()
            let original = try await backing.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: html))
            let backend = NormalizingDraftSaveBackend(
                backing: backing, behavior: .refuseDiscard(.backendSpecific(message: "Changed in another app."))
            )
            let harness = try Harness(backend: backend, original: original, isServerSourced: isServerSourced)
            defer { harness.dispose() }
            try await harness.prepare()
            let mounted = try #require(harness.mounted)
            if refusesDiscard {
                await mounted.discardDraft()
                await harness.render { harness.mounted?.currentErrorMessage != nil }
                #expect(harness.closeCount == 0)
            }
            let newer = try await saveElsewhere(original, body: "Newer", in: backing)
            // The editor may still publish its opening HTML.
            for _ in 0 ..< 5 {
                harness.host?.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(10))
            }

            #expect(!mounted.flushedDismissalState().isDirty)
            #expect(mounted.handleMacCloseRequest(reason))
            #expect(harness.closeCount == 1)
            #expect(!mounted.isDismissalSaveInFlight)
            _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
            #expect(await backend.saveAttemptCount() == 0)
            #expect(try await backing.draft(for: original.id) == newer)
        }
    }

    @Test("quitting stops the countdown of a reopened draft nobody touched and keeps a newer version")
    func quitDuringCountdownKeepsNewerVersion() async throws {
        let backing = MockBackend()
        let original = try await backing.save(draft: Draft(
            id: UUID().uuidString, to: [Correspondent(email: "recipient@example.invalid")], subject: "Offer", htmlBody: "Old"
        ))
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failFirstSaves(0))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        mounted.performSendButtonAction()
        try #require(mounted.flushedDismissalState().isUndoSendPending)
        let newer = try await saveElsewhere(original, body: "Newer", in: backing)

        #expect(mounted.handleMacCloseRequest(.teardown))
        #expect(harness.closeCount == 1)
        #expect(!mounted.flushedDismissalState().isUndoSendPending)
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
        #expect(await backend.saveAttemptCount() == 0)
        #expect(try await backing.draft(for: original.id) == newer)
    }

    @Test("a reopened draft nobody touched is never taken for an edited one", arguments: [
        "", "\n\nHello\n\n", "a&nbsp;&nbsp;b  c", "e\u{301}\u{2028}x", "One<br><br>-- <br>Henrik<br>",
        "<p>Hello</p>\r\n<p>World</p>\r\n", "<div>Hello</div><div><br></div><div>World</div>",
        "<table><tbody><tr><td>a</td><td>b</td></tr></tbody></table>", "<ol><li>one</li><li>two</li></ol>after",
        "Hi<br><br>On Mon, Bob wrote:<br>&gt; Can you come?<br>",
        "Hi<br><br><div class=\"gmail_quote\"><blockquote class=\"gmail_quote\">Old</blockquote></div>",
    ], ["richText", "plainText"])
    func untouchedIsClean(html: String, format: String) async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(id: UUID().uuidString, subject: " Offer ", htmlBody: html))
        let harness = try Harness(backend: backend, original: original, format: format)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        // The editor may still publish its opening text and HTML.
        for _ in 0 ..< 20 {
            harness.host?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(!mounted.flushedDismissalState().isDirty)
    }

    @Test("every edit in a reopened plain text draft counts, also next to the quote and in the signature",
          arguments: ["belowQuote", "aboveQuote", "signature"], ["window", "teardown", "countdown"])
    func plainTextEditIsKept(edit: String, ending: String) async throws {
        let backend = MockBackend()
        let quote = "On Mon, Bob wrote:<br>&gt; Can you come?"
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString, to: [Correspondent(email: "recipient@example.invalid")], subject: "Re: Offer",
            htmlBody: edit == "aboveQuote" ? quote + "<br><br>Hi Bob" : "Hi Bob<br><br>" + quote,
            quoteBoundary: DraftQuoteBoundary(marker: "On Mon, Bob wrote:", edge: edit == "aboveQuote" ? .top : .bottom)
        ))
        let harness = try Harness(backend: backend, original: original, format: "plainText")
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        let editor = try #require(harness.editor)
        #expect(!mounted.flushedDismissalState().isDirty)
        if edit == "signature" {
            mounted.applySignatureSelection(ComposeSignatureOption(id: "work", title: "Work", body: "Yes. Tuesday."))
        } else {
            let end = NSRange(location: (editor.string as NSString).length, length: 0)
            editor.insertText(
                edit == "belowQuote" ? "\n\nYes. Tuesday." : "Yes. Tuesday.\n\n",
                replacementRange: edit == "belowQuote" ? end : NSRange(location: 0, length: 0)
            )
        }
        await harness.render { editor.string.contains("Tuesday") && mounted.flushedDismissalState().isDirty }

        // The same answer lets the autosave start, and makes Cancel on iPhone ask first.
        let state = mounted.flushedDismissalState()
        #expect(state.isDirty)
        #expect(ComposeDismissalPolicy.decision(for: state) == .askDeleteOrSave)
        if ending == "countdown" {
            mounted.performSendButtonAction()
            try #require(mounted.flushedDismissalState().isUndoSendPending)
        }
        _ = mounted.handleMacCloseRequest(ending == "window" ? .window : .teardown)
        await harness.render { harness.closeCount == 1 }
        #expect(harness.closeCount == 1)
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
        #expect(try await backend.draft(for: original.id)?.htmlBody.contains("Tuesday") == true)
    }

    @Test("text removed after a failed save or send does not come back when the window closes",
          arguments: ["autosave", "send"], [ComposeMacCloseReason.window, .teardown])
    func removedTextStaysRemoved(written: String, reason: ComposeMacCloseReason) async throws {
        let backing = MockBackend()
        let original = try await backing.save(draft: Draft(
            id: UUID().uuidString, to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Offer", htmlBody: "Price is 100"
        ))
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .storeOnceThenRecover)
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        let editor = try #require(harness.editor)
        editor.insertText(" and our floor is 70", replacementRange: NSRange(location: 12, length: 0))
        await harness.render { mounted.flushedDismissalState().isDirty }
        if written == "autosave" {
            await mounted.autoSaveDraftAfterInactivity()
        } else {
            await mounted.send(bypassingSendGuard: true)
        }
        try #require(await backing.draft(for: original.id)?.htmlBody.contains("floor") == true)
        #expect(harness.completions.isEmpty)
        await harness.render { editor.isEditable }

        editor.insertText("", replacementRange: NSRange(location: 12, length: 20))
        await harness.render { mounted.currentDraft().htmlBody == "Price is 100" }
        #expect(editor.string == "Price is 100")
        #expect(mounted.flushedDismissalState().isDirty, "the account holds other text than the screen")
        _ = mounted.handleMacCloseRequest(reason)
        await harness.render { harness.closeCount == 1 }
        #expect(harness.closeCount == 1)
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
        #expect(try await backing.draft(for: original.id)?.htmlBody == "Price is 100")
    }

    // MARK: What the account can hold

    @Test("a reopened draft nobody edited still closes without a connection after its Send failed",
          arguments: [ComposeMacCloseReason.window, .teardown])
    func untouchedDraftClosesAfterFailedSend(reason: ComposeMacCloseReason) async throws {
        let backing = MockBackend()
        let original = try await backing.save(draft: Draft(
            id: UUID().uuidString, to: [Correspondent(email: "recipient@example.invalid")], subject: "Offer", htmlBody: "Old"
        ))
        // Like JMAP: nothing works offline, and no copy of a failed write stays on this device.
        let gate = ComposeWriteGate()
        await gate.open()
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failThroughGate(gate))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        await mounted.send(bypassingSendGuard: true)
        await harness.render { mounted.currentErrorMessage != nil }
        try #require(mounted.currentErrorMessage?.hasPrefix("Couldn't send") == true)

        // Cancel on iPhone and leaving Brev there read the same state.
        let state = mounted.flushedDismissalState()
        #expect(!state.isDirty)
        #expect(ComposeDismissalPolicy.decision(for: state) == .closeNow)
        #expect(mounted.handleMacCloseRequest(reason))
        #expect(harness.closeCount == 1)
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
        #expect(await backend.saveAttemptCount() == 1, "only the send reached the account")
        #expect(try await backing.draft(for: original.id) == original)
    }

    @Test("text whose Send stopped because the saved draft is gone is saved again on close",
          arguments: CopyAfterStoppedSend.allCases, [false, true])
    func textIsSavedAfterSendFindsDraftGone(copy: CopyAfterStoppedSend, reopened: Bool) async throws {
        let backing = MockBackend()
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .stopSend(leaving: copy))
        let harness: Harness
        if reopened {
            harness = try await Harness(backend: backend, original: backing.save(draft: Draft(
                id: UUID().uuidString, to: [Correspondent(email: "recipient@example.invalid")],
                subject: "Letter", htmlBody: "A long letter"
            )))
            try await harness.prepare()
        } else {
            harness = try Harness(backend: backend, prefill: ComposePrefill(
                to: ["recipient@example.invalid"], subject: "Letter", bodyText: "A long letter"
            ))
            await harness.render { harness.editor != nil }
            await harness.mounted?.autoSaveDraftAfterInactivity()
        }
        defer { harness.dispose() }
        let mounted = try #require(harness.mounted)
        let draft = mounted.currentDraft()
        try #require(await backing.draft(for: draft.id)?.remoteID == draft.remoteID)
        #expect(!mounted.flushedDismissalState().isDirty, "Drafts holds the screen")

        await mounted.send(bypassingSendGuard: true)
        #expect(await backend.lateAnswerCount() == 0, "the error does not wait for an account that does not answer")
        await harness.render { mounted.currentErrorMessage != nil }
        #expect(mounted.currentErrorMessage == ComposePresentation.sendErrorMessage(for: CopyAfterStoppedSend.error))
        #expect(try await backing.draft(for: draft.id) == nil)

        // Cancel on iPhone and leaving Brev there read the same state.
        let state = mounted.flushedDismissalState()
        #expect(state.isDirty, "only this window is sure to have the text")
        #expect(ComposeDismissalPolicy.decision(for: state) == .askDeleteOrSave)
        #expect(ComposeDismissalPolicy.backgroundDecision(for: state, isSendingOrSaving: false) == .save)
        _ = mounted.handleMacCloseRequest(reopened ? .window : .teardown)
        await harness.render { harness.closeCount == 1 }
        #expect(harness.closeCount == 1)
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
        #expect(draft.htmlBody.contains("A long letter"))
        #expect(try await backing.draft(for: draft.id)?.htmlBody == draft.htmlBody)
    }

    @Test("a reopened draft with no copy on this device closes unchanged after a Send that stored none")
    func untouchedServerDraftClosesAfterFailedSend() async throws {
        let backing = MockBackend()
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failSend)
        let original = Draft(
            id: UUID().uuidString, remoteID: "server-draft", to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Offer", htmlBody: "Old"
        )
        let harness = try Harness(backend: backend, original: original, isServerSourced: true)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        await mounted.send(bypassingSendGuard: true)
        await harness.render { mounted.currentErrorMessage != nil }
        try #require(mounted.currentErrorMessage?.hasPrefix("Couldn't send") == true)
        #expect(!mounted.flushedDismissalState().isDirty)
        #expect(mounted.handleMacCloseRequest(.window))
        #expect(harness.closeCount == 1)
        #expect(await backend.saveAttemptCount() == 0)
    }

    @Test("a message whose Send failed before any save is kept on close, edited or not", arguments: [false, true])
    func newMessageIsKeptAfterFailedSend(edited: Bool) async throws {
        let backing = MockBackend()
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failSend)
        let harness = try Harness(backend: backend, prefill: ComposePrefill(
            to: ["recipient@example.invalid"], subject: "From a link", bodyText: "Prefilled"
        ))
        defer { harness.dispose() }
        await harness.render { harness.editor != nil }
        let mounted = try #require(harness.mounted)
        let editor = try #require(harness.editor)
        #expect(!mounted.flushedDismissalState().isDirty)
        if edited {
            editor.insertText(" and typed", replacementRange: NSRange(location: 9, length: 0))
            await harness.render { mounted.flushedDismissalState().isDirty }
        }
        await mounted.send(bypassingSendGuard: true)
        await harness.render { mounted.currentErrorMessage != nil }

        #expect(mounted.flushedDismissalState().isDirty)
        _ = mounted.handleMacCloseRequest(.window)
        await harness.render { harness.closeCount == 1 }
        #expect(harness.closeCount == 1)
        #expect(try await backing.draft(for: mounted.currentDraft().id)?.htmlBody.contains("Prefilled") == true)
    }

    @Test("text from a failed save does not come back when an earlier save matches the screen again",
          arguments: ["window", "teardown", "autosave"])
    func removedTextStaysRemovedAfterLaterFailure(ending: String) async throws {
        let backing = MockBackend()
        let original = try await backing.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: "Price is 100"))
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failSave(2, storesIt: true))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        let editor = try #require(harness.editor)
        editor.insertText(" each", replacementRange: NSRange(location: 12, length: 0))
        await harness.render { mounted.flushedDismissalState().isDirty }
        await mounted.autoSaveDraftAfterInactivity()
        #expect(!mounted.flushedDismissalState().isDirty, "Drafts holds the screen")

        editor.insertText(" and our floor is 70", replacementRange: NSRange(location: 17, length: 0))
        await harness.render { mounted.flushedDismissalState().isDirty }
        await mounted.autoSaveDraftAfterInactivity()
        try #require(await backing.draft(for: original.id)?.htmlBody.contains("floor") == true)
        editor.insertText("", replacementRange: NSRange(location: 17, length: 20))
        await harness.render { mounted.currentDraft().htmlBody == "Price is 100 each" }

        let state = mounted.flushedDismissalState()
        #expect(state.isDirty)
        #expect(ComposeDismissalPolicy.decision(for: state) == .askDeleteOrSave)
        #expect(ComposeDismissalPolicy.backgroundDecision(for: state, isSendingOrSaving: false) == .save)
        await harness.render { mounted.isAutoSaveScheduled }
        #expect(mounted.isAutoSaveScheduled)
        if ending == "autosave" {
            await mounted.autoSaveDraftAfterInactivity()
            #expect(!mounted.flushedDismissalState().isDirty)
        } else {
            _ = mounted.handleMacCloseRequest(ending == "window" ? .window : .teardown)
            await harness.render { harness.closeCount == 1 }
            #expect(harness.closeCount == 1)
            _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
        }
        #expect(try await backing.draft(for: original.id)?.htmlBody == "Price is 100 each")
    }

    @Test("a file that was uploaded but did not get into the draft is saved on close")
    func uploadedFileMissingFromTheDraftIsSaved() async throws {
        let backing = MockBackend()
        let original = try await backing.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: "Text"))
        // The first save stores the text, and the second one adds the file.
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failSave(2, storesIt: false))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("Keep".utf8).write(to: file)
        await mounted.importAttachments(from: [file])
        await mounted.saveDraft()
        await harness.render { mounted.currentErrorMessage != nil }
        #expect(harness.closeCount == 0)
        #expect(try await backing.draft(for: original.id)?.attachmentIDs.isEmpty == true)

        #expect(mounted.flushedDismissalState().isDirty)
        #expect(!mounted.handleMacCloseRequest(.window))
        await harness.render { harness.closeCount == 1 }
        #expect(harness.closeCount == 1)
        #expect(try await backing.draft(for: original.id)?.attachmentIDs.count == 1)
    }

    @Test("a window stays open for an image that is still being read, also when Drafts holds the rest")
    func imageBeingReadKeepsTheWindowOpen() async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: "Text"))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        await mounted.autoSaveDraftAfterInactivity()
        // The editor's delegate is private, and only it has the registry of this window.
        let delegate = try Mirror(reflecting: #require(harness.editor?.delegate as AnyObject?))
        let registry = try #require(delegate.descendant("inlineImageRegistry") as? ComposeInlineImageRegistry)
        let image = try #require(registry.beginImport())
        #expect(!mounted.handleMacCloseRequest(.window))
        #expect(harness.closeCount == 0)
        registry.finishImport(image)
        #expect(mounted.handleMacCloseRequest(.window))
        #expect(harness.closeCount == 1)
    }

    @Test("quitting during the countdown does not write a draft again that already holds the screen")
    func quitDuringCountdownKeepsSavedDraft() async throws {
        let backing = MockBackend()
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failFirstSaves(0))
        let harness = try Harness(backend: backend, prefill: ComposePrefill(
            to: ["recipient@example.invalid"], subject: "From a link", bodyText: "Prefilled"
        ))
        defer { harness.dispose() }
        await harness.render { harness.editor != nil }
        let mounted = try #require(harness.mounted)
        await mounted.autoSaveDraftAfterInactivity()
        mounted.performSendButtonAction()
        try #require(mounted.flushedDismissalState().isUndoSendPending)

        #expect(mounted.handleMacCloseRequest(.teardown))
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
        #expect(await backend.saveAttemptCount() == 1)
        #expect(try await savedDrafts(in: backing).filter { $0.subject == "From a link" }.count == 1)
    }

    // MARK: New replies and forwards

    private static func received(snippet: String) -> MessageHeader {
        MessageHeader(
            id: "received-\(UUID().uuidString)", threadID: "thread", folderID: "inbox",
            from: Correspondent(name: "Bob", email: "bob@example.invalid"),
            to: [Correspondent(email: "sender@example.invalid")], subject: "Dinner", snippet: snippet,
            date: Date(timeIntervalSince1970: 1_750_000_000), messageID: nil
        )
    }

    /// Lays out for a while: the editor publishes its opening text and HTML after the first pass.
    private func settle(_ harness: Harness) async {
        for _ in 0 ..< 20 {
            harness.host?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("a new reply or forward answered only below the quoted original counts as edited",
          arguments: ["reply", "forward"], ["plainText", "richText"])
    func textBelowQuoteIsKept(kind: String, format: String) async throws {
        for ending in ["window", "teardown", "autosave"] {
            let backing = MockBackend()
            let backend = NormalizingDraftSaveBackend(
                backing: backing, behavior: .normal, quotedText: "Can you come?\nWhich day?"
            )
            let header = Self.received(snippet: "Can you come?")
            let harness = try Harness(
                backend: backend, format: format,
                replyingTo: kind == "reply" ? header : nil, forwardingFrom: kind == "forward" ? header : nil
            )
            defer { harness.dispose() }
            await harness.render { harness.editor?.string.contains("Which day?") == true }
            await settle(harness)
            let mounted = try #require(harness.mounted)
            let editor = try #require(harness.editor)
            #expect(!mounted.flushedDismissalState().isDirty)
            #expect(!mounted.isAutoSaveScheduled)

            for character in "\n\nYes. Tuesday." {
                let end = NSRange(location: (editor.string as NSString).length, length: 0)
                editor.insertText(String(character), replacementRange: end)
            }
            await harness.render { mounted.isAutoSaveScheduled && mounted.flushedDismissalState().isDirty }
            let state = mounted.flushedDismissalState()
            #expect(state.isDirty)
            #expect(ComposeDismissalPolicy.decision(for: state) == .askDeleteOrSave)
            #expect(mounted.isAutoSaveScheduled)
            let id = mounted.currentDraft().id
            if ending == "autosave" {
                await mounted.autoSaveDraftAfterInactivity()
            } else {
                _ = mounted.handleMacCloseRequest(ending == "window" ? .window : .teardown)
                await harness.render { harness.closeCount == 1 }
                #expect(harness.closeCount == 1)
                _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
            }
            let saved = try #require(await backing.draft(for: id)?.htmlBody)
            #expect(saved.contains("Which day?") && saved.contains("Yes. Tuesday."))
        }
    }

    /// Originals whose full text looks like the end of a quote or like the user's own signature.
    static let originals = [
        "Can you come?\nWhich day?",
        "See below.\n\n---------- Forwarded message ----------\nFrom: ada@example.invalid\n\nCan you come?",
        "Can you come?\n\n-- \nHenrik",
        "Can you come?\n\n-- \nHenrik\n\nOn Mon, Ada wrote:\n> Hello",
        "",
    ]

    @Test("an untouched reply or forward closes without a draft, also once Brev filled in the quote or the signature",
          arguments: ["reply", "forward"], ["plainText", "richText"])
    func untouchedReplyLeavesNoDraft(kind: String, format: String) async throws {
        for (original, signature) in Self.originals.flatMap({ [($0, nil), ($0, "local"), ($0, "server")] }) {
            let backing = MockBackend()
            let arrival = ComposeWriteGate()
            let backend = NormalizingDraftSaveBackend(
                backing: backing, behavior: .normal, quotedText: original,
                signature: signature == "server" ? "Henrik" : nil, arrival: arrival
            )
            let header = Self.received(snippet: "Can you come?")
            let local = ComposeSignatureContext(
                selectedSignatureID: "work", options: [ComposeSignatureOption(id: "work", title: "Work", body: "Henrik")]
            )
            let harness = try Harness(
                backend: backend, format: format, signatureContext: signature == "local" ? local : nil,
                replyingTo: kind == "reply" ? header : nil, forwardingFrom: kind == "forward" ? header : nil
            )
            defer { harness.dispose() }
            await harness.render { harness.editor != nil }
            let mounted = try #require(harness.mounted)
            #expect(!mounted.flushedDismissalState().isDirty, "\(original), \(signature ?? "-"), before")
            await arrival.open()
            await settle(harness)
            #expect(signature == nil || harness.editor?.string.contains("-- \nHenrik") == true)
            #expect(!mounted.flushedDismissalState().isDirty, "\(original), \(signature ?? "-"), after")
            #expect(!mounted.isAutoSaveScheduled)
            #expect(mounted.handleMacCloseRequest(.window))
            #expect(harness.closeCount == 1)
            #expect(await backend.saveAttemptCount() == 0)
        }
    }

    @Test("a reply stays untouched when the full quote arrives while the editor's first HTML is on its way",
          arguments: [0, 20, 30, 40, 45, 50])
    func fullQuoteDuringFirstHTML(delay: Int) async throws {
        let arrival = ComposeWriteGate()
        let backend = NormalizingDraftSaveBackend(
            backing: MockBackend(), behavior: .normal, quotedText: "Can you come?\nWhich day?", arrival: arrival
        )
        let harness = try Harness(
            backend: backend, format: "richText", replyingTo: Self.received(snippet: "Can you come?")
        )
        defer { harness.dispose() }
        await harness.render { harness.editor != nil }
        let mounted = try #require(harness.mounted)
        try await Task.sleep(for: .milliseconds(delay))
        await arrival.open()
        // No layout here: the first HTML comes due before the editor shows the full quote.
        try await Task.sleep(for: .milliseconds(100))
        await harness.render { harness.editor?.string.contains("Which day?") == true }
        await settle(harness)
        #expect(!mounted.flushedDismissalState().isDirty)
        #expect(!mounted.isAutoSaveScheduled)
        #expect(mounted.handleMacCloseRequest(.window))
        #expect(await backend.saveAttemptCount() == 0)
    }

    @Test("text typed below the quote before the signature or the full quote arrives still counts",
          arguments: ["plainText", "richText"], ["signature", "quote"])
    func textBelowQuoteSurvivesLateRewrite(format: String, late: String) async throws {
        let backing = MockBackend()
        let arrival = ComposeWriteGate()
        let backend = NormalizingDraftSaveBackend(
            backing: backing, behavior: .normal, quotedText: "Can you come?\nWhich day?",
            signature: late == "signature" ? "Henrik" : nil, arrival: arrival
        )
        let harness = try Harness(backend: backend, format: format, replyingTo: Self.received(snippet: "Can you come?"))
        defer { harness.dispose() }
        await harness.render { harness.editor != nil }
        await settle(harness)
        let mounted = try #require(harness.mounted)
        let editor = try #require(harness.editor)
        editor.insertText("\nYes.", replacementRange: NSRange(location: (editor.string as NSString).length, length: 0))
        await arrival.open()
        await settle(harness)
        #expect(editor.string.contains("-- \nHenrik") == (late == "signature"))
        #expect(mounted.flushedDismissalState().isDirty)
        let id = mounted.currentDraft().id
        _ = mounted.handleMacCloseRequest(.window)
        await harness.render { harness.closeCount == 1 }
        #expect(try await backing.draft(for: id)?.htmlBody.contains("Yes.") == true)
    }

    // MARK: Files of a forwarded message

    private func forward(
        _ files: ComposeOriginalFiles, from backing: MockBackend, as kind: String = "forward",
        saveGate: ComposeWriteGate? = nil, uploads: ComposeStagedFiles? = nil,
        quote: String = "See attached.", arrival: ComposeWriteGate? = nil
    ) async throws -> Harness {
        let backend = NormalizingDraftSaveBackend(
            backing: backing, behavior: saveGate.map { .saveThroughGate($0) } ?? .normal,
            files: uploads, quotedText: quote, originalFiles: files, arrival: arrival
        )
        let header = Self.received(snippet: "See attached.")
        let harness = try Harness(
            backend: backend, format: "plainText",
            replyingTo: kind == "forward" ? nil : header, forwardingFrom: kind == "forward" ? header : nil
        )
        await harness.render { harness.editor != nil }
        return harness
    }

    /// Everything has loaded or failed.
    private func waitForFiles(_ harness: Harness) async throws -> ComposeView {
        let mounted = try #require(harness.mounted)
        await harness.render { mounted.currentForwardedFiles.missing.allSatisfy { $0.errorMessage != nil } }
        await settle(harness)
        return mounted
    }

    private func type(_ text: String, in harness: Harness) async throws {
        try #require(harness.editor).insertText(text, replacementRange: NSRange(location: 0, length: 0))
        let mounted = try #require(harness.mounted)
        await harness.render { mounted.flushedDismissalState().isDirty }
        #expect(mounted.flushedDismissalState().isDirty)
    }

    private func contents(of draft: Draft, in backing: MockBackend) async throws -> [String] {
        try await backing.localDraftAttachments(for: draft).map {
            "\($0.filename) \($0.mimeType) \(String(bytes: $0.data, encoding: .utf8) ?? "-")"
        }
    }

    @Test("a saved forward has the original message's files, and a reply has none", arguments: ["forward", "reply"])
    func savedForwardHasFiles(kind: String) async throws {
        let backing = MockBackend()
        let harness = try await forward(ComposeOriginalFiles(["Q3, report.pdf", "logo.png"]), from: backing, as: kind)
        defer { harness.dispose() }
        let mounted = try await waitForFiles(harness)
        try await type("For you.\n", in: harness)

        await mounted.saveDraft()

        #expect(harness.closeCount == 1)
        let draft = try #require(await backing.draft(for: mounted.currentDraft().id))
        #expect(draft.htmlBody.contains("For you."))
        #expect(try await contents(of: draft, in: backing) == (kind == "reply" ? [] : [
            "Q3, report.pdf application/pdf bytes of Q3, report.pdf", "logo.png image/png bytes of logo.png"
        ]))
    }

    @Test("two forwards of one message are each sent with the file")
    func sentForwardsHaveFiles() async throws {
        let backing = MockBackend()
        let sent = ComposeDraftSendProbe()
        backing.sendHandler = { draft, _ in
            await sent.record(draft: draft, sourceID: nil, saveAttemptsBeforeSend: 0)
            return SendResult(sentMessageID: "sent")
        }
        let files = ComposeOriginalFiles(["report.pdf"])
        for _ in 0 ..< 2 {
            let harness = try await forward(files, from: backing)
            defer { harness.dispose() }
            let mounted = try await waitForFiles(harness)
            mounted.addRecipient("recipient@example.invalid")

            await mounted.send(bypassingSendGuard: true)

            #expect(harness.acceptedSends.count == 1)
            let draft = try #require(await sent.snapshot().sentDraft)
            #expect(draft.id == mounted.currentDraft().id)
            #expect(try await contents(of: draft, in: backing) == ["report.pdf application/pdf bytes of report.pdf"])
        }
    }

    @Test("a forward opens at once and is not sent or closed while a file is loading")
    func forwardWaitsForFiles() async throws {
        let backing = MockBackend()
        let gate = ComposeWriteGate()
        let harness = try await forward(ComposeOriginalFiles(["report.pdf"], gate: gate), from: backing)
        defer { harness.dispose() }
        let mounted = try #require(harness.mounted)
        await harness.render { mounted.currentForwardedFiles.rows.map(\.filename) == ["report.pdf"] }
        #expect(mounted.currentForwardedFiles.rows.map(\.filename) == ["report.pdf"])
        #expect(mounted.currentAttachments.isEmpty)
        try await type("For you.\n", in: harness)
        mounted.addRecipient("recipient@example.invalid")
        await harness.render { mounted.currentDraft().htmlBody.contains("See attached.") }

        await mounted.send(bypassingSendGuard: true)
        #expect(harness.acceptedSends.isEmpty)
        let refusal = try #require(mounted.currentErrorMessage)
        #expect(refusal.contains("still loading"))
        #expect(!mounted.handleMacCloseRequest(.window))
        await harness.render { !mounted.isDismissalSaveInFlight }
        await settle(harness)
        #expect(harness.closeCount == 0)
        #expect(mounted.currentErrorMessage == refusal)
        // The text is safe already.
        #expect(try await backing.draft(for: mounted.currentDraft().id)?.htmlBody.contains("For you.") == true)

        await gate.open()
        _ = try await waitForFiles(harness)
        #expect(mounted.currentErrorMessage == nil)
        #expect(!mounted.handleMacCloseRequest(.window))
        await harness.render { harness.closeCount == 1 }
        let draft = try #require(await backing.draft(for: mounted.currentDraft().id))
        #expect(try await contents(of: draft, in: backing) == ["report.pdf application/pdf bytes of report.pdf"])
    }

    @Test("a file that does not load is named and holds the message back until it loads or is removed",
          arguments: [false, true])
    func brokenFileIsNamed(retries: Bool) async throws {
        let backing = MockBackend()
        let files = ComposeOriginalFiles(["broken.pdf", "report.pdf"], broken: ["broken.pdf"])
        let harness = try await forward(files, from: backing)
        defer { harness.dispose() }
        let mounted = try await waitForFiles(harness)
        #expect(mounted.currentAttachments.map(\.filename) == ["report.pdf"])
        let broken = try #require(mounted.currentForwardedFiles.rows.first)
        #expect(mounted.currentForwardedFiles.rows.count == 1)
        #expect(broken.errorMessage?.contains("broken.pdf") == true)
        mounted.addRecipient("recipient@example.invalid")

        await mounted.send(bypassingSendGuard: true)
        #expect(harness.acceptedSends.isEmpty)
        #expect(mounted.currentErrorMessage != nil)
        await mounted.saveDraft()
        #expect(harness.closeCount == 0)
        #expect(mounted.currentErrorMessage != nil)

        if retries {
            await files.repair()
            mounted.retryForwardedFile(broken)
        } else {
            mounted.removeForwardedFile(broken)
        }
        _ = try await waitForFiles(harness)
        #expect(mounted.currentForwardedFiles.rows.isEmpty)
        #expect(mounted.currentErrorMessage == nil)
        await mounted.send(bypassingSendGuard: true)
        let draft = try #require(harness.acceptedSends.first?.0)
        #expect(draft.attachmentIDs.count == (retries ? 2 : 1))
    }

    @Test("a forward whose original message does not load says that files can be missing")
    func unreadableOriginalIsNamed() async throws {
        let files = ComposeOriginalFiles(["report.pdf"], broken: [ComposeOriginalFiles.message])
        let harness = try await forward(files, from: MockBackend())
        defer { harness.dispose() }
        let mounted = try await waitForFiles(harness)
        let row = try #require(mounted.currentForwardedFiles.rows.first)
        #expect(row.errorMessage != nil)
        mounted.addRecipient("recipient@example.invalid")
        await mounted.send(bypassingSendGuard: true)
        #expect(harness.acceptedSends.isEmpty)

        await files.repair()
        mounted.retryForwardedFile(row)
        _ = try await waitForFiles(harness)
        await harness.render { mounted.currentAttachments.count == 1 }
        #expect(mounted.currentForwardedFiles.missing.isEmpty)
        #expect(mounted.currentAttachments.map(\.filename) == ["report.pdf"])
        #expect(await files.listCount == 2, "The quote and the files share one download.")
        await mounted.send(bypassingSendGuard: true)
        #expect(harness.acceptedSends.count == 1)
    }

    @Test("a file removed while it loads stays away and does not hold up the next one")
    func removedFileStaysAway() async throws {
        let backing = MockBackend()
        let gate = ComposeWriteGate()
        let files = ComposeOriginalFiles(["large.pdf", "report.pdf"], gate: gate)
        let harness = try await forward(files, from: backing)
        defer { harness.dispose() }
        let mounted = try #require(harness.mounted)
        await harness.render { mounted.currentForwardedFiles.rows.count == 2 }

        try mounted.removeForwardedFile(#require(mounted.currentForwardedFiles.rows.first))
        await settle(harness)
        #expect(await files.downloads == ["large.pdf", "report.pdf"])
        await gate.open()
        _ = try await waitForFiles(harness)

        #expect(mounted.currentAttachments.map(\.filename) == ["report.pdf"])
    }

    @Test("an untouched forward closes without a draft before and after its files arrive",
          arguments: [false, true], [ComposeMacCloseReason.window, .teardown])
    func untouchedForwardWithFilesLeavesNoDraft(arrives: Bool, reason: ComposeMacCloseReason) async throws {
        let backing = MockBackend()
        let gate = ComposeWriteGate()
        let files = ComposeOriginalFiles(["one.pdf", "two.pdf"], gate: gate)
        let harness = try await forward(files, from: backing)
        let mounted = try #require(harness.mounted)
        await harness.render { mounted.currentForwardedFiles.rows.count == 2 }
        if arrives {
            await gate.open()
            _ = try await waitForFiles(harness)
            #expect(mounted.currentAttachments.count == 2)
        }
        #expect(!mounted.flushedDismissalState().isDirty)
        #expect(!mounted.isAutoSaveScheduled)

        #expect(mounted.handleMacCloseRequest(reason))
        #expect(harness.closeCount == 1)
        harness.dispose()
        await gate.open()
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))

        #expect(try await backing.draft(for: mounted.currentDraft().id) == nil)
        #expect(await files.downloads.count == (arrives ? 2 : 1), "A closed window loads nothing more.")
    }

    @Test("removing a file that has arrived is an edit")
    func removedAttachmentIsKeptOut() async throws {
        let backing = MockBackend()
        let harness = try await forward(ComposeOriginalFiles(["one.pdf", "two.pdf"]), from: backing)
        defer { harness.dispose() }
        let mounted = try await waitForFiles(harness)
        #expect(mounted.currentAttachments.count == 2)

        try mounted.removeAttachment(#require(mounted.currentAttachments.first))
        await harness.render { mounted.flushedDismissalState().isDirty }
        #expect(mounted.flushedDismissalState().isDirty)
        await mounted.saveDraft()

        let draft = try #require(await backing.draft(for: mounted.currentDraft().id))
        #expect(try await contents(of: draft, in: backing) == ["two.pdf application/pdf bytes of two.pdf"])
    }

    @Test("quitting while an edited forward loads its files still saves them with the text")
    func teardownWaitsForFiles() async throws {
        let backing = MockBackend()
        let gate = ComposeWriteGate()
        let harness = try await forward(ComposeOriginalFiles(["one.pdf", "two.pdf"], gate: gate), from: backing)
        let mounted = try #require(harness.mounted)
        await harness.render { mounted.currentForwardedFiles.rows.count == 2 }
        try await type("For you.\n", in: harness)
        let id = mounted.currentDraft().id

        #expect(mounted.handleMacCloseRequest(.teardown))
        #expect(harness.closeCount == 1)
        harness.dispose()
        await gate.open()
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))

        let draft = try #require(await backing.draft(for: id))
        #expect(draft.htmlBody.contains("For you."))
        #expect(try await contents(of: draft, in: backing) == [
            "one.pdf application/pdf bytes of one.pdf", "two.pdf application/pdf bytes of two.pdf"
        ])
    }

    /// Attaches a file of the user's own while the files of the original message are still loading.
    private func attachOwnFile(in harness: Harness) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("own.txt")
        try Data("mine".utf8).write(to: url)
        let mounted = try #require(harness.mounted)
        await mounted.importAttachments(from: [url])
        #expect(mounted.currentAttachments.map(\.filename) == ["own.txt"])
    }

    /// The names of the files in the stored draft, once they are `expected` or after a while.
    private func storedFiles(_ expected: [String], of id: Draft.ID, in backing: MockBackend) async throws -> [String] {
        var names: [String] = []
        for _ in 0 ..< 500 {
            // A save between the two reads makes the first one outdated, and the next round reads again.
            if let draft = try await backing.draft(for: id),
               let files = try? await backing.localDraftAttachments(for: draft) {
                names = files.map(\.filename)
            }
            if names == expected { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        return names
    }

    @Test("a forwarded file that arrives while the text is being saved is in the draft", arguments: [false, true])
    func fileArrivingDuringSaveIsKept(closesWindow: Bool) async throws {
        let backing = MockBackend()
        let (gate, saveGate) = (ComposeWriteGate(), ComposeWriteGate())
        let harness = try await forward(ComposeOriginalFiles(["report.pdf"], gate: gate), from: backing, saveGate: saveGate)
        defer { harness.dispose() }
        let mounted = try #require(harness.mounted)
        await harness.render { mounted.currentForwardedFiles.rows.map(\.filename) == ["report.pdf"] }
        try await type("For you.\n", in: harness)

        let save = Task {
            if closesWindow { mounted.handleMacCloseRequest(.window) } else { await mounted.saveDraft() }
        }
        await saveGate.waitForVisitor()
        await gate.open()
        _ = try await waitForFiles(harness)
        #expect(mounted.currentAttachments.map(\.filename) == ["report.pdf"])
        await saveGate.open()
        await save.value
        await harness.render { harness.closeCount == 1 }

        #expect(harness.closeCount == 1)
        #expect(mounted.currentErrorMessage == nil)
        let draft = try #require(await backing.draft(for: mounted.currentDraft().id))
        #expect(try await contents(of: draft, in: backing) == ["report.pdf application/pdf bytes of report.pdf"])
    }

    @Test("leaving Brev saves the user's own file at once and each forwarded file when it arrives", arguments: [false, true])
    func backgroundSaveDoesNotWaitForFiles(oneArrivesDuringSave: Bool) async throws {
        let backing = MockBackend()
        let (gate, saveGate) = (ComposeWriteGate(), ComposeWriteGate())
        let files = ComposeOriginalFiles(["one.pdf", "two.pdf"], gate: gate)
        let harness = try await forward(files, from: backing, saveGate: saveGate)
        defer { harness.dispose() }
        let mounted = try #require(harness.mounted)
        await harness.render { mounted.currentForwardedFiles.rows.count == 2 }
        try await attachOwnFile(in: harness)
        try await type("For you.\n", in: harness)
        let id = mounted.currentDraft().id

        let save = Task { await mounted.saveForBackground() }
        await saveGate.waitForVisitor()
        if oneArrivesDuringSave {
            await gate.letOnePass()
            await harness.render { mounted.currentAttachments.count == 2 }
        }
        await saveGate.open()
        let first = oneArrivesDuringSave ? ["own.txt", "one.pdf"] : ["own.txt"]
        #expect(try await storedFiles(first, of: id, in: backing) == first)

        await gate.open()
        await save.value
        let draft = try #require(await backing.draft(for: id))
        #expect(draft.htmlBody.contains("For you."))
        #expect(try await storedFiles(["own.txt", "one.pdf", "two.pdf"], of: id, in: backing)
            == ["own.txt", "one.pdf", "two.pdf"])
        #expect(harness.closeCount == 0)
    }

    @Test("the full quote that arrives while Brev saves in the background does not hold back the user's own file")
    func backgroundSaveSurvivesQuote() async throws {
        let backing = MockBackend()
        let (gate, saveGate, arrival) = (ComposeWriteGate(), ComposeWriteGate(), ComposeWriteGate())
        let harness = try await forward(
            ComposeOriginalFiles(["report.pdf"], gate: gate), from: backing, saveGate: saveGate,
            quote: "See attached. Kind regards", arrival: arrival
        )
        defer { harness.dispose() }
        let mounted = try #require(harness.mounted)
        try await attachOwnFile(in: harness)
        let id = mounted.currentDraft().id

        let save = Task { await mounted.saveForBackground() }
        await saveGate.waitForVisitor()
        await arrival.open()
        await harness.render { mounted.currentDraft().htmlBody.contains("Kind regards") }
        await saveGate.open()
        #expect(try await storedFiles(["own.txt"], of: id, in: backing) == ["own.txt"])
        let draft = try #require(await backing.draft(for: id))
        #expect(draft.htmlBody.contains("Kind regards"))

        await gate.open()
        await save.value
        #expect(try await storedFiles(["own.txt", "report.pdf"], of: id, in: backing) == ["own.txt", "report.pdf"])
    }

    @Test("quitting saves the user's own file without waiting for the forwarded ones")
    func teardownSavesOwnFileFirst() async throws {
        let backing = MockBackend()
        let (gate, uploads) = (ComposeWriteGate(), ComposeStagedFiles())
        let harness = try await forward(ComposeOriginalFiles(["report.pdf"], gate: gate), from: backing, uploads: uploads)
        let mounted = try #require(harness.mounted)
        await harness.render { mounted.currentForwardedFiles.rows.map(\.filename) == ["report.pdf"] }
        try await attachOwnFile(in: harness)
        try await type("For you.\n", in: harness)
        let id = mounted.currentDraft().id

        #expect(mounted.handleMacCloseRequest(.teardown))
        harness.dispose()
        #expect(try await storedFiles(["own.txt"], of: id, in: backing) == ["own.txt"])

        await gate.open()
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
        #expect(try await storedFiles(["own.txt", "report.pdf"], of: id, in: backing) == ["own.txt", "report.pdf"])
        #expect(await uploads.stagedCount == 2, "The second save keeps the file that is already in the draft.")
    }

    @Test("a window that let go of its draft leaves no copy when nothing on screen was changed")
    func attemptIsForgottenWithTheDraft() async throws {
        let backing = MockBackend()
        let original = try await backing.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: "Old"))
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .storeOnceThenRecover)
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        await mounted.autoSaveDraftAfterInactivity()
        let newer = try await saveElsewhere(original, body: "Newer", in: backing)
        await mounted.discardDraft()
        await harness.render { harness.mounted?.currentErrorMessage != nil }
        #expect(harness.closeCount == 0)

        #expect(mounted.handleMacCloseRequest(.window))
        #expect(harness.closeCount == 1)
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(60))
        #expect(try await savedDrafts(in: backing).map(\.id) == [newer.remoteID])
    }

    @Test("a draft that an autosave already wrote is not written again on close, and a recovered one is saved once",
          arguments: [false, true], [false, true])
    func closeWritesOnlyWhatDraftsLacks(recovery: Bool, autosaved: Bool) async throws {
        let backing = MockBackend()
        let original = try await backing.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: "Text"))
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failFirstSaves(0))
        let harness = try Harness(backend: backend, original: original, recovery: recovery)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        if autosaved { await mounted.autoSaveDraftAfterInactivity() }
        _ = mounted.handleMacCloseRequest(.window)
        await harness.render { harness.closeCount == 1 }
        #expect(harness.closeCount == 1)
        #expect(await backend.saveAttemptCount() == (recovery || autosaved ? 1 : 0))
        #expect(harness.storedRecovery == nil)
    }

    @Test("Discard keeps a version of the draft that was saved elsewhere, and says so", arguments: [false, true])
    func discardKeepsAnotherWindowsVersion(edited: Bool) async throws {
        let name = "ComposeDraftPreservationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for ending in ["close", "discard"] {
            let backing = MockBackend()
            let original = try await backing.save(draft: Draft(id: UUID().uuidString, subject: "Offer", htmlBody: "Old"))
            let accountID = backing.account.id
            updateComposeDraftRecovery(for: .savedDraft(original), accountID: accountID, sourceID: nil, defaults: defaults)
            let harness = try Harness(backend: backing, original: original, sharedDefaults: defaults)
            try #require(harness.storedRecovery?.draftID == original.id)
            defer { harness.dispose() }
            try await harness.prepare()
            let mounted = try #require(harness.mounted)
            if edited {
                let editor = try #require(harness.editor)
                editor.insertText(
                    " and typed here",
                    replacementRange: NSRange(location: (editor.string as NSString).length, length: 0)
                )
                await harness.render { mounted.flushedDismissalState().isDirty }
            }
            let newer = try await saveElsewhere(original, body: "Three new paragraphs", in: backing)

            await mounted.discardDraft()
            await harness.render { harness.mounted?.currentErrorMessage != nil }
            #expect(harness.closeCount == 0)
            #expect(harness.mounted?.currentErrorMessage == "This draft was changed elsewhere, so it was not deleted. "
                + "Anything you save here becomes a separate draft.")
            #expect(try await backing.draft(for: original.id) == newer)
            // The next launch must not look for a crashed message in it.
            #expect(harness.storedRecovery == nil)

            // The window can still be closed or discarded, and the newer version survives either way.
            if ending == "discard" {
                await harness.mounted?.discardDraft()
            } else {
                _ = harness.mounted?.handleMacCloseRequest(.window)
            }
            await harness.render { harness.closeCount == 1 }
            #expect(harness.closeCount == 1)
            #expect(try await backing.draft(for: original.id) == newer)
            let others = try await savedDrafts(in: backing).filter { $0.id != newer.remoteID }
            #expect(others.count == (edited && ending == "close" ? 1 : 0))
            guard let other = others.first else { continue }
            let kept = try #require(await backing.draft(for: other.id))
            #expect(kept.id != original.id)
            #expect(kept.htmlBody.contains("typed here"))
        }
    }

    @Test("text kept after a refused Discard takes its files along, and the other version keeps its own")
    func separateDraftHasItsOwnFiles() async throws {
        let backing = MockBackend()
        let source = try await backing.sourceID(for: backing.currentMailbox())
        let id = UUID().uuidString
        let cid = "photo@brev.inline"
        let file = try await backing.uploadAttachment(
            draftID: id, data: Data("file".utf8), filename: "a.txt", mimeType: "text/plain", sourceID: source
        )
        let image = try await backing.stageInlineAttachment(
            draftID: id, contentID: cid, filename: "photo.png", mimeType: "image/png",
            data: ComposeRichTextV2Tests.minimalPNG, sourceID: source
        )
        let original = try await backing.save(draft: Draft(
            id: id, subject: "Offer", htmlBody: "<strong>Old</strong> <img src=\"cid:\(cid)\">", attachmentIDs: [file, image]
        ), sourceID: source)
        let harness = try await Harness(
            backend: backing, original: original, sourceID: source,
            attachments: backing.localDraftAttachments(for: original, sourceID: source)
        )
        defer { harness.dispose() }
        try await harness.prepare()
        await harness.render { harness.editor != nil }
        let mounted = try #require(harness.mounted)
        let editor = try #require(harness.editor)
        editor.insertText("Typed. ", replacementRange: NSRange(location: 0, length: 0))
        await harness.render { mounted.flushedDismissalState().isDirty }
        let newer = try await saveElsewhere(original, body: "Newer <img src=\"cid:\(cid)\">", in: backing)

        await mounted.discardDraft()
        await harness.render { harness.mounted?.currentErrorMessage != nil }
        _ = harness.mounted?.handleMacCloseRequest(.window)
        await harness.render { harness.closeCount == 1 }
        #expect(harness.closeCount == 1)

        #expect(try await backing.draft(for: id) == newer)
        #expect(try await backing.localDraftAttachments(for: newer).map(\.id) == [file, image])
        let other = try #require(await savedDrafts(in: backing).first { $0.id != newer.remoteID })
        let kept = try #require(await backing.draft(for: other.id))
        #expect(kept.htmlBody.contains("Typed."))
        #expect(Set(kept.attachmentIDs).isDisjoint(with: newer.attachmentIDs))
        let files = try await backing.localDraftAttachments(for: kept)
        #expect(Set(files.map(\.data)) == [Data("file".utf8), ComposeRichTextV2Tests.minimalPNG])
    }

    @Test("Discard deletes what this window wrote itself, also when the save or send failed after storing it here",
          arguments: ["autosave", "failedSaves", "failedSend"])
    func discardDeletesOwnVersions(written: String) async throws {
        let backing = MockBackend()
        let id = UUID().uuidString
        var original = Draft(
            id: id, to: [Correspondent(email: "recipient@example.invalid")], subject: "Offer", htmlBody: "Old"
        )
        // A draft the server lacks is sent without being saved first.
        if written != "failedSend" { original = try await backing.save(draft: original) }
        let backend = NormalizingDraftSaveBackend(
            backing: backing, behavior: written == "autosave" ? .failFirstSaves(0) : .storeOnceThenFail
        )
        let harness = try Harness(backend: backend, original: original, isServerSourced: written == "failedSend")
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        let editor = try #require(harness.editor)
        func type(_ text: String) async {
            let before = editor.string
            editor.insertText(text, replacementRange: NSRange(location: (before as NSString).length, length: 0))
            await harness.render { mounted.flushedDismissalState().isDirty && editor.string != before }
        }
        await type(" one")
        if written == "failedSend" {
            await mounted.send(bypassingSendGuard: true)
        } else {
            await mounted.autoSaveDraftAfterInactivity()
            // The account stored " one" and never sees " two".
            await type(" two")
            if written == "failedSaves" { await mounted.autoSaveDraftAfterInactivity() }
        }
        #expect(try await backing.draft(for: id)?.htmlBody.contains("one") == true)

        await harness.mounted?.discardDraft()
        await harness.render { harness.closeCount == 1 }
        #expect(harness.closeCount == 1)
        #expect(try await backing.draft(for: id) == nil)
    }

    @Test("native edit and Send retain restored rich semantics", arguments: [false, true], [false, true])
    func editRoundTrip(recovery: Bool, send: Bool) async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: UUID().uuidString,
            htmlBody: "<strong>Bold</strong> <em>Italic</em> <u>Underline</u> "
                + "<a href=\"https://example.invalid/help\">Link</a><br>Second paragraph"
        ))
        let harness = try Harness(backend: backend, original: original, recovery: recovery)
        defer { harness.dispose() }
        try await harness.prepare()
        let native = try #require(harness.editor)
        let before = native.string
        native.insertText(" edited", replacementRange: NSRange(location: (before as NSString).length, length: 0))
        harness.host?.layoutSubtreeIfNeeded()
        let mounted = try #require(harness.mounted)
        let html: String
        if send {
            await mounted.send(bypassingSendGuard: true)
            let sent = try #require(await backend.folders().first { $0.role == .sent })
            let header = try #require(await backend.messages(in: sent, pageToken: nil).0.first { $0.subject == original.subject })
            html = try #require(await backend.body(for: header.id).html)
        } else {
            await mounted.saveDraft()
            html = try #require(await backend.draft(for: original.remoteID ?? original.id)).htmlBody
        }
        #expect(html.contains("<strong>Bold</strong>"))
        #expect(html.contains("<em>Italic</em>"))
        #expect(html.contains("<u>Underline</u>"))
        #expect(html.contains("<a href=\"https://example.invalid/help\">Link</a>"))
        #expect(html.contains("<br>Second paragraph edited"))
    }

    @Test(
        "plain and empty controls remain editable",
        arguments: ["", "Plain &amp; escaped<br>Second line"],
        ["plainText", "richText"]
    )
    func plainAndEmpty(html: String, format: String) async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(id: UUID().uuidString, subject: "Control", htmlBody: html))
        let harness = try Harness(backend: backend, original: original, format: format)
        defer { harness.dispose() }
        try await harness.prepare()
        #expect(harness.editor != nil)
        await harness.mounted?.saveDraft()
        #expect(try await backend.draft(for: original.remoteID ?? original.id)?.htmlBody == html)
    }

    @Test("a reopened reply relocks its quote only with a saved boundary", arguments: [true, false])
    func replyQuoteBoundary(hasBoundary: Bool) async throws {
        let backend = MockBackend()
        let marker = "On Jan 1, Ada wrote:"
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            threadID: "thread",
            inReplyToMessageID: "<reply@example.invalid>",
            subject: "Re: Hello",
            htmlBody: "Thanks<br>\(marker)<blockquote>first</blockquote>",
            quoteBoundary: hasBoundary ? DraftQuoteBoundary(marker: marker, edge: .bottom) : nil
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let native = try #require(harness.editor)
        let text = native.string
        #expect(text == "Thanks\n\(marker)\n> first")
        await harness.mounted?.saveDraft()
        #expect(try await backend.draft(for: original.remoteID ?? original.id) == original)
        // Save briefly disables the editor; typing before SwiftUI re-enables it is dropped.
        await harness.render { native.isEditable }

        let quoteLocation = (text as NSString).range(of: "first").location
        native.insertText("X", replacementRange: NSRange(location: quoteLocation, length: 0))
        #expect(native.string.contains("Xfirst") == !hasBoundary)
        native.insertText(" edited", replacementRange: NSRange(location: 6, length: 0))
        await harness.mounted?.saveDraft()
        let edited = try #require(await backend.draft(for: original.remoteID ?? original.id))
        #expect(edited.htmlBody.contains("Thanks edited"))
        #expect(edited.inReplyToMessageID == original.inReplyToMessageID)
        #expect(edited.threadID == original.threadID)
        #expect(edited.quoteBoundary == original.quoteBoundary)
    }

    @Test("a server-sourced Draft opens only through the explicit path", arguments: [true, false])
    func serverSourcedOpen(isServerSourced: Bool) async throws {
        let backend = MockBackend()
        let original = Draft(id: UUID().uuidString, remoteID: "server-message", subject: "Elsewhere",
                             htmlBody: "<div dir=\"ltr\">Written elsewhere</div>")
        let harness = try Harness(backend: backend, original: original, isServerSourced: isServerSourced)
        defer { harness.dispose() }
        try await harness.prepare()
        #expect((harness.editor?.string == "Written elsewhere") == isServerSourced)
        #expect((harness.editor == nil) == !isServerSourced)
    }

    @Test("restored edits survive preview and editor return without reimport")
    func previewRetainsEdits() async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            subject: "Preview",
            htmlBody: "<strong>Bold</strong> plain <em>Italic</em><br>End"
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let native = try #require(harness.editor)
        let text = native.string
        native.insertText(" edited", replacementRange: NSRange(location: (text as NSString).length, length: 0))
        harness.mounted?.toggleHTMLPreview()
        await harness.render { !native.isEditable }
        #expect(!native.isEditable)
        harness.mounted?.toggleHTMLPreview()
        await harness.render { native.isEditable }
        #expect(native.isEditable)
        let returnedEditor = try #require(harness.editor)
        #expect(returnedEditor.string == text + " edited")
        #expect(ComposeRichTextHTMLSerializer.html(from: returnedEditor.attributedString()).contains("<em>Italic</em>"))
        await harness.mounted?.saveDraft()
        let persisted = try #require(await backend.draft(for: original.remoteID ?? original.id))
        #expect(persisted.htmlBody.contains("<strong>Bold"))
        #expect(persisted.htmlBody.contains("<em>Italic</em>"))
        #expect(persisted.htmlBody.contains("edited"))
    }

    @Test("restoration pending blocks persistence and Send before mounting the editor")
    func pending() async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Pending",
            htmlBody: "<strong>Original</strong>"
        ))
        let harness = try Harness(backend: backend, original: original, recovery: true)
        defer { harness.dispose() }
        #expect(harness.editor == nil)
        await harness.mounted?.saveDraft()
        await harness.mounted?.autoSaveDraftAfterInactivity()
        await harness.mounted?.autoSaveDraftOnDismiss()
        await harness.mounted?.send(bypassingSendGuard: true)
        #expect(try await backend.draft(for: original.remoteID ?? original.id) == original)
    }

    @Test("signature changes preserve restored mixed emphasis and Unicode text")
    func signaturePreservesBody() async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            subject: "Signature",
            htmlBody: "<strong>Bold 🌱</strong> plain <em>Italic</em><br>End"
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let native = try #require(harness.editor)
        for body in ["Sign 🌱", "Sign 🌿", "Sign e\u{301}", "Sign é"] {
            harness.mounted?.applySignatureSelection(ComposeSignatureOption(id: "signature", title: "Signature", body: body))
            await harness.render { native.string.hasSuffix(body) }
            let html = ComposeRichTextHTMLSerializer.html(from: native.attributedString())
            #expect(html.contains("<strong>Bold 🌱</strong>"))
            #expect(html.contains("<em>Italic</em>"))
            #expect(native.string.hasSuffix(body))
        }
        harness.mounted?.applySignatureSelection(nil)
        await harness.render { !native.string.contains("Sign") }
        await harness.mounted?.saveDraft()
        #expect(try await backend.draft(for: original.remoteID ?? original.id)?.htmlBody == original.htmlBody)
    }

    @Test("source-scoped restoration preserves owned payloads and canonical metadata", arguments: [false, true], [false, true])
    func metadataAndAttachments(recovery: Bool, autosave: Bool) async throws {
        let backend = MockBackend()
        let mailbox = try await backend.currentMailbox()
        let source = backend.sourceID(for: mailbox)
        var draft = Draft(
            id: UUID().uuidString,
            identityID: "retained-alias",
            threadID: "retained-thread",
            to: [Correspondent(name: "Recipient", email: "recipient@example.invalid")],
            cc: [Correspondent(name: "Copy", email: "cc@example.invalid")],
            bcc: [Correspondent(name: "Blind copy", email: "bcc@example.invalid")],
            subject: "Metadata",
            htmlBody: "<strong>Retained</strong>",
            scheduledFor: Date(timeIntervalSince1970: 2_000_000_000),
            readReceiptRequest: ReadReceiptRequest(notificationTo: "receipt@example.invalid"),
            readReceiptResponse: ReadReceiptResponse(
                finalRecipient: "sender@example.invalid",
                originalMessageID: "<original@example.invalid>"
            ),
            securityMode: .signAndEncrypt
        )
        draft.attachmentIDs = try await [backend.uploadAttachment(
            draftID: draft.id,
            data: Data([0, 1, 2, 255]),
            filename: "owned.bin",
            mimeType: "application/octet-stream",
            sourceID: source
        )]
        let original = try await backend.save(draft: draft, sourceID: source)
        let payloads = try await backend.localDraftAttachments(for: original, sourceID: source)
        let harness = try Harness(
            backend: backend,
            original: original,
            recovery: recovery,
            sourceID: source,
            attachments: payloads
        )
        defer { harness.dispose() }
        try await harness.prepare()
        #expect(harness.editor != nil)
        if autosave {
            await harness.mounted?.autoSaveDraftAfterInactivity()
        } else {
            await harness.mounted?.saveDraft()
        }
        let persisted = try #require(await backend.draft(for: original.remoteID ?? original.id, sourceID: source))
        #expect(persisted == original)
        #expect(try await backend.localDraftAttachments(for: persisted, sourceID: source) == payloads)
        #expect(harness.completions.count == 1)
    }

    @Test("cancelling a pending restore preserves the exact recovery hint",
          arguments: ["close", "teardown", "task"], [false, true])
    func cancellationDuringLookup(path: String, missing: Bool) async throws {
        let draft = Draft(id: "delayed", remoteID: "remote-delayed", subject: "Delayed", htmlBody: "<strong>Original</strong>")
        let backend = DraftLookupProbe(canonical: missing ? nil : draft, holdsLookup: true)
        let harness = try Harness(backend: backend, original: draft, recovery: true)
        defer { harness.dispose() }
        let hint = try #require(harness.storedRecovery)
        let mounted = try #require(harness.mounted)
        let task = Task { await mounted.restoreDraftIfNeeded() }
        await backend.waitForLookup()
        await mounted.saveDraft()
        await mounted.send(bypassingSendGuard: true)
        await mounted.autoSaveDraftAfterInactivity()
        switch path {
        case "close":
            mounted.close()
        case "teardown":
            harness.host?.rootView = AnyView(EmptyView())
            harness.host?.layoutSubtreeIfNeeded()
        default:
            task.cancel()
        }
        // Close marks a dismissal save synchronously. Check this composer
        // before yielding, even if another window is still saving.
        #expect(!mounted.isDismissalSaveInFlight)
        await backend.releaseLookup()
        await task.value
        harness.host?.layoutSubtreeIfNeeded()
        #expect(harness.editor == nil)
        #expect(harness.closeCount == (path == "close" ? 1 : 0))
        await mounted.saveDraft()
        await mounted.autoSaveDraftOnDismiss()
        await mounted.send(bypassingSendGuard: true)
        #expect(await backend.writeCount == 0)
        #expect(await backend.bodyReadCount == 0)
        #expect(harness.storedRecovery == hint)
    }

    @Test("missing and foreign-owned attachment IDs fail closed", arguments: [false, true])
    func unownedPayloads(foreign: Bool) async throws {
        let backend = MockBackend()
        let id = foreign
            ? try await backend.uploadAttachment(
                draftID: "another-draft",
                data: Data([1]),
                filename: "foreign.txt",
                mimeType: "text/plain"
            )
            : "server-only-id"
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            subject: "Unsafe payload",
            htmlBody: "<strong>Body</strong>",
            attachmentIDs: [id]
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        #expect(harness.editor == nil)
        await harness.mounted?.saveDraft()
        await harness.mounted?.autoSaveDraftAfterInactivity()
        await harness.mounted?.send(bypassingSendGuard: true)
        #expect(try await backend.draft(for: original.remoteID ?? original.id) == original)
    }

    // Nested blockquotes (#278) and semantic tables (#3) reopen non-destructively in richText
    // mode while plainText mode, malformed quotes, styled/colspan tables, and unsupported
    // editable-prefix markup fail closed.
    @Test("unsafe, lossy, inline and plain-mode formatted drafts fail closed", arguments: [
        ("<img src=\"https://example.invalid/image.png\">", "richText"),
        ("<img src=\"cid:local\">", "richText"),
        ("<style>body { background: url(https://example.invalid/bg) }</style>Text", "richText"),
        ("<table style=\"color:red\"><tr><td colspan=\"2\">Styled table</td></tr></table>", "richText"),
        ("<blockquote><blockquote>Nested quote</blockquote></blockquote>", "plainText"),
        ("<blockquote>Unclosed quote", "richText"),
        (
            "<table style=\"background:#fff\"><tr><td>Top</td></tr></table><blockquote type=\"cite\">Quoted</blockquote>",
            "richText"
        ),
        ("<script>alert(1)</script>Top<blockquote type=\"cite\">Quoted</blockquote>", "richText"),
        ("<strong>Formatted</strong>", "plainText")
    ])
    func unsafeRefused(fixture: (String, String)) async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Unsafe",
            htmlBody: fixture.0
        ))
        let harness = try Harness(backend: backend, original: original, format: fixture.1)
        defer { harness.dispose() }
        try await harness.prepare()
        #expect(harness.editor == nil)
        await harness.mounted?.saveDraft()
        await harness.mounted?.autoSaveDraftAfterInactivity()
        await harness.mounted?.autoSaveDraftOnDismiss()
        await harness.mounted?.send(bypassingSendGuard: true)
        #expect(try await backend.draft(for: original.remoteID ?? original.id) == original)
        harness.mounted?.close()
        #expect(harness.closeCount == 1)
    }

    @Test("reopened drafts with nested, styled, Gmail, and Outlook quotes preserve originalHTML on no-edit Save and autosave",
          arguments: [
              "<strong>Reply</strong><br><br><blockquote>Outer<blockquote>Inner</blockquote></blockquote>",
              "<p>Reply</p><blockquote type=\"cite\" style=\"border-left: 2px solid #ccc\"><div>Styled quote</div></blockquote>",
              "<div dir=\"ltr\">Reply</div><br><div class=\"gmail_quote\"><div class=\"gmail_attr\">On Mon, Alice wrote:<br></div><blockquote class=\"gmail_quote\" style=\"margin:0\"><table><tr><td>Webmail table</td></tr></table></blockquote></div>",
              "<div dir=\"ltr\">Reply</div><div id=\"divRplyFwdMsg\" dir=\"ltr\"><b>From:</b> Alice</div><div><p>Outlook body</p></div>"
          ], [false, true])
    func preservedQuoteNoEditSave(html: String, autosave: Bool) async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            threadID: "thread-preserved",
            inReplyToMessageID: "<parent@example.invalid>",
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Re: Preserved thread",
            htmlBody: html
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()

        let native = try #require(harness.editor)
        #expect(native.string == "Reply")
        let mounted = try #require(harness.mounted)
        if autosave {
            await mounted.autoSaveDraftAfterInactivity()
        } else {
            await mounted.saveDraft()
        }
        let persisted = try #require(await backend.draft(for: original.remoteID ?? original.id))
        #expect(persisted.htmlBody == html)
        #expect(persisted.threadID == original.threadID)
        #expect(persisted.inReplyToMessageID == original.inReplyToMessageID)
    }

    @Test("editing top reply preserves rich formatting and keeps quoted HTML tail byte-for-byte on Save and Send",
          arguments: [false, true])
    func preservedQuoteEditRoundTrip(send: Bool) async throws {
        let backend = MockBackend()
        let quoteTail = """
        <div class="gmail_quote"><div dir="ltr" class="gmail_attr">On Mon, Alice wrote:<br></div>\
        <blockquote class="gmail_quote" style="margin:0;border-left:1px solid #ccc">\
        <table><tr><td style="padding:4px">Nested webmail cell</td></tr></table>\
        </blockquote></div>
        """
        let originalHTML = "<strong>Thanks</strong> for sending<br><br>\(quoteTail)"
        let subject = "Re: Preserved edit \(UUID().uuidString)"
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            threadID: "thread-edit-quote",
            inReplyToMessageID: "<parent-edit@example.invalid>",
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: subject,
            htmlBody: originalHTML
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()

        let native = try #require(harness.editor)
        #expect(native.string == "Thanks for sending")
        native.insertText(" this over!", replacementRange: NSRange(location: (native.string as NSString).length, length: 0))
        harness.host?.layoutSubtreeIfNeeded()

        let mounted = try #require(harness.mounted)
        let resultingHTML: String
        if send {
            await mounted.send(bypassingSendGuard: true)
            let sent = try #require(await backend.folders().first { $0.role == .sent })
            let header = try #require(await backend.messages(in: sent, pageToken: nil).0.first { $0.subject == subject })
            let body = try await backend.body(for: header.id)
            resultingHTML = try #require(body.html)
            let plainText = try #require(body.plainText)
            #expect(plainText.contains("Thanks for sending this over!"))
            #expect(plainText.contains("Nested webmail cell"))
        } else {
            await mounted.saveDraft()
            let saved = try #require(await backend.draft(for: original.remoteID ?? original.id))
            #expect(saved.threadID == original.threadID)
            #expect(saved.inReplyToMessageID == original.inReplyToMessageID)
            resultingHTML = saved.htmlBody
        }

        #expect(resultingHTML.contains("<strong>Thanks</strong> for sending this over!"))
        #expect(resultingHTML.hasSuffix("<br><br>\(quoteTail)"))
    }

    @Test("legacy bodyText snapshot without canonical local proof opens a blank message and is not saved")
    func legacyWithoutProof() async throws {
        let backend = MockBackend()
        let absent = Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Legacy",
            htmlBody: "Legacy text"
        )
        let harness = try Harness(backend: backend, original: absent, recovery: true)
        defer { harness.dispose() }
        let hint = try #require(harness.storedRecovery)
        try await harness.prepare()
        await harness.render { harness.editor != nil }
        #expect(harness.editor?.string == "")
        #expect(harness.storedRecovery == hint)
        await harness.mounted?.autoSaveDraftAfterInactivity()
        await harness.mounted?.autoSaveDraftOnDismiss()
        harness.mounted?.close()
        #expect(harness.storedRecovery == hint)
        #expect(try await backend.draft(for: absent.id) == nil)
        #expect(harness.completions.isEmpty)
    }

    @Test("a refused recovery opens a blank message and preserves the hint",
          arguments: ["stale", "missing", "list", "unowned"])
    func refusedRecoveryFallsBack(kind: String) async throws {
        let backend = MockBackend()
        var hint = Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Recovery hint",
            htmlBody: "<strong>Original</strong>"
        )
        switch kind {
        case "list": hint.htmlBody = "<ul><li>Item<ul><li>Nested</li></ul></li></ul>"
        case "unowned": hint.attachmentIDs = ["server-only-id"]
        default: break
        }
        if kind != "missing" { hint = try await backend.save(draft: hint) }
        let original = try await backend.draft(for: hint.remoteID ?? hint.id)
        var snapshotSource = hint
        if kind == "stale" { snapshotSource.subject = "Unsaved newer subject" }
        let harness = try Harness(backend: backend, original: snapshotSource, recovery: true)
        defer { harness.dispose() }
        let before = try #require(harness.storedRecovery)
        try await harness.prepare()
        await harness.render { harness.editor != nil }
        let mounted = try #require(harness.mounted)
        #expect(harness.editor?.string == "")
        #expect(harness.storedRecovery == before)
        // The blank message has no recipients, subject or body, so autosave writes nothing.
        await mounted.autoSaveDraftAfterInactivity()
        #expect(harness.completions.isEmpty)
        #expect(try await backend.draft(for: hint.remoteID ?? hint.id) == original)
        // Typing starts a new Draft; the refused one stays as it was.
        #expect(!mounted.locksSenderToOriginalSource, "a blank message may use any sender")
        let editor = try #require(harness.editor)
        editor.insertText("Fresh start", replacementRange: NSRange(location: 0, length: 0))
        harness.host?.layoutSubtreeIfNeeded()
        await mounted.saveDraft()
        guard case .savedDraft(let fresh)? = harness.completions.first else {
            Issue.record("A typed blank message should save as a new Draft")
            return
        }
        #expect(fresh.id != hint.id)
        #expect(fresh.remoteID != hint.remoteID)
        #expect(try await backend.draft(for: hint.remoteID ?? hint.id) == original)
    }

    @Test("an explicit prefill never mixes with a pending recovery", arguments: [true, false])
    func prefillTakesPrecedence(available: Bool) async throws {
        let draft = Draft(id: "unrelated", to: [Correspondent(email: "old@example.invalid")], subject: "Previous")
        let backend = DraftLookupProbe(canonical: available ? draft : nil)
        let prefill = ComposePrefill(to: ["new@example.invalid"], subject: "New", bodyText: "Shared text")
        let harness = try Harness(backend: backend, original: draft, recovery: true, prefill: prefill)
        defer { harness.dispose() }
        let hint = try #require(harness.storedRecovery)
        try await harness.prepare()
        let current = try #require(harness.mounted?.currentDraft())
        #expect(current.id != draft.id)
        #expect(current.to.map(\.email) == prefill.to)
        #expect(current.subject == prefill.subject)
        #expect(harness.editor?.string == prefill.bodyText)
        #expect(await backend.lookupIDs.isEmpty)
        harness.host?.rootView = AnyView(EmptyView())
        harness.host?.layoutSubtreeIfNeeded()
        #expect(harness.storedRecovery == hint)
    }

    @Test("closing a recovered new message forgets its pointer", arguments: ["close", "save", "teardown"])
    func closeForgetsRecovery(path: String) async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Recovered",
            htmlBody: "Recovered body"
        ))
        let harness = try Harness(backend: backend, original: original, recovery: true)
        defer { harness.dispose() }
        try await harness.prepare()
        #expect(harness.editor?.string == "Recovered body")
        let mounted = try #require(harness.mounted)
        #expect(mounted.locksSenderToOriginalSource, "a recovered Draft stays in its own mailbox")
        await mounted.autoSaveDraftAfterInactivity()
        #expect(harness.storedRecovery != nil, "an autosave while open keeps crash recovery")
        switch path {
        case "save": await mounted.saveDraft()
        case "close": mounted.close()
        default:
            harness.host?.rootView = AnyView(EmptyView())
            harness.host?.layoutSubtreeIfNeeded()
        }
        await harness.render { harness.storedRecovery == nil }
        #expect(harness.storedRecovery == nil)
        #expect(try await backend.draft(for: original.remoteID ?? original.id) == original)
    }

    @Test(
        "macOS restart boundary preserves saved and crash-recovered rich drafts across separate sessions",
        arguments: [false, true]
    )
    func restartBoundaryPreservesRichDraft(editedBeforeRestart: Bool) async throws {
        let backend = MockBackend()
        let mailbox = try await backend.currentMailbox()
        let source = backend.sourceID(for: mailbox)
        let defaultsName = "ComposeDraftPreservationTests.restart.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }

        let initialHTML = "<strong>Intro</strong> <em>note</em><ul><li>Alpha</li><li>Beta</li></ul><div><br></div>End"
        let saved = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Restart boundary macOS",
            htmlBody: initialHTML
        ), sourceID: source)

        // Session 1: open, optionally edit + autosave, then tear down host without explicit close.
        let session1 = try Harness(
            backend: backend,
            original: saved,
            recovery: false,
            sourceID: source,
            sharedDefaults: defaults
        )
        try await session1.prepare()
        let editor1 = try #require(session1.editor)
        if editedBeforeRestart {
            editor1.insertText(" persisted", replacementRange: NSRange(location: (editor1.string as NSString).length, length: 0))
            session1.host?.layoutSubtreeIfNeeded()
        }
        await session1.mounted?.autoSaveDraftAfterInactivity()
        let afterSession1 = try #require(await backend.draft(for: saved.remoteID ?? saved.id, sourceID: source))
        let recoverySnapshot = try #require(
            ComposeDraftRecoveryStore.load(accountID: backend.account.id, sourceID: source, defaults: defaults)
        )
        #expect(recoverySnapshot.draftID == afterSession1.id)
        session1.dispose(removeDefaults: false)

        // Session 2: fresh ComposeView recovering from persisted Draft + recovery store.
        let session2 = try Harness(
            backend: backend,
            original: afterSession1,
            recovery: true,
            sourceID: source,
            sharedDefaults: defaults
        )
        defer { session2.dispose(removeDefaults: false) }
        try await session2.prepare()
        let editor2 = try #require(session2.editor)
        if editedBeforeRestart {
            #expect(editor2.string.hasSuffix("End persisted"))
        } else {
            #expect(editor2.string == "Intro note\nAlpha\nBeta\n\nEnd")
        }
        await session2.mounted?.saveDraft()
        let afterSession2 = try #require(await backend.draft(for: afterSession1.remoteID ?? afterSession1.id, sourceID: source))
        #expect(afterSession2.htmlBody == afterSession1.htmlBody)
        #expect(afterSession2.htmlBody.contains("<strong>Intro</strong>"))
        #expect(afterSession2.htmlBody.contains("<em>note</em>"))
        #expect(afterSession2.htmlBody.contains("<ul><li>Alpha</li><li>Beta</li></ul>"))
        if editedBeforeRestart {
            #expect(afterSession2.htmlBody.contains("End persisted"))
        }
    }

    @Test("A native Unicode-only edit survives immediate Save without rewriting the quote")
    func literalEditorChangeSurvivesSave() async throws {
        let backend = MockBackend()
        // A flat blockquote is editable. Use a nested quote to exercise the preserved tail.
        let quote = "<blockquote>Original <blockquote>Cafe\u{301}</blockquote></blockquote>"
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString, subject: "Literal edit", htmlBody: "Cafe\u{301}<br><br>\(quote)"
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        let editor = try #require(harness.editor)
        try #require(editor.string.utf16.elementsEqual("Cafe\u{301}".utf16))
        editor.insertText("\u{E9}", replacementRange: NSRange(location: 3, length: 2))
        await mounted.saveDraft()
        let saved = try #require(await backend.draft(for: original.remoteID ?? original.id))
        #expect(saved.htmlBody.utf8.elementsEqual("Caf\u{E9}<br><br>\(quote)".utf8))
    }

    @Test("File-backed recovery keeps both attachments through plain-text refusal and rich Save", arguments: [false, true])
    func fileBackedRecoveryPreservesAttachments(fileFirst: Bool) async throws {
        let name = "ComposeDraftPreservationTests.\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        func reopen() -> MockBackend {
            MockBackend(persistenceDirectory: directory, automaticDeliveryEnabled: false)
        }

        let backend = reopen()
        let mailbox = try await backend.currentMailbox()
        let source = backend.sourceID(for: mailbox)
        let id = UUID().uuidString
        let cid = "photo@brev.inline"
        let png = ComposeRichTextV2Tests.minimalPNG
        let text = Data("Separate file".utf8)
        let inline = try await backend.stageInlineAttachment(
            draftID: id, contentID: cid, filename: "photo.png", mimeType: "image/png", data: png, sourceID: source
        )
        let file = try await backend.uploadAttachment(
            draftID: id, data: text, filename: "note.txt", mimeType: "text/plain", sourceID: source
        )
        // Ordinary mock drafts live in memory. Cancel a future mock send to keep an editable draft in the journal.
        _ = try await backend.send(draft: Draft(
            id: id,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Before edit",
            htmlBody: "<strong>Photo</strong> <img src=\"cid:\(cid)\">",
            attachmentIDs: fileFirst ? [file, inline] : [inline, file],
            scheduledFor: Date().addingTimeInterval(3600)
        ), sourceID: source)
        let queued = try #require(backend.pendingScheduledSends().first)
        var canceled = try #require(await backend.cancelScheduledSend(id: queued.id))
        canceled.subject = "After edit"
        let original = try await backend.save(draft: canceled, sourceID: source)
        let payloads = try await backend.localDraftAttachments(for: original, sourceID: source)
        #expect(payloads.map(\.data) == (fileFirst ? [text, png] : [png, text]))
        let accountID = backend.account.id
        updateComposeDraftRecovery(for: .savedDraft(original), accountID: accountID, sourceID: source, defaults: defaults)
        let hint = try #require(ComposeDraftRecoveryStore.load(accountID: accountID, sourceID: source, defaults: defaults))

        let plain = try Harness(
            backend: reopen(), original: original, recovery: true, format: "plainText", sourceID: source, sharedDefaults: defaults
        )
        try await plain.prepare()
        let blank = try #require(plain.mounted?.currentDraft())
        #expect(blank.id != original.id)
        #expect(blank.htmlBody.isEmpty && blank.remoteID == nil)
        #expect(blank.to.isEmpty && blank.subject.isEmpty && blank.attachmentIDs.isEmpty)
        plain.mounted?.close()
        plain.dispose(removeDefaults: false)
        #expect(plain.completions.isEmpty)
        // Require the stored hint before the next harness can seed one itself.
        try #require(plain.storedRecovery == hint)

        let rich = try Harness(
            backend: reopen(), original: original, recovery: true, sourceID: source, sharedDefaults: defaults
        )
        defer { rich.dispose(removeDefaults: false) }
        try await rich.prepare()
        await rich.render { rich.editor != nil }
        let editor = try #require(rich.editor)
        let html = ComposeRichTextHTMLSerializer.html(from: editor.attributedString())
        #expect(html.contains("<strong>Photo</strong>"))
        #expect(html.contains("src=\"cid:\(cid)\""))
        let mounted = try #require(rich.mounted)
        await mounted.saveDraft()
        guard case .savedDraft(let saved)? = rich.completions.first else {
            Issue.record("The recovered draft did not save")
            return
        }
        #expect(saved == original)
        await rich.render { rich.storedRecovery == nil }
        #expect(rich.storedRecovery == nil)

        let reader = reopen()
        let persisted = try #require(await reader.draft(for: original.remoteID ?? original.id, sourceID: source))
        #expect(persisted == original)
        #expect(try await reader.localDraftAttachments(for: persisted, sourceID: source) == payloads)
    }

    @Test("a failed dismissal write leaves the recovery record in place", arguments: [false, true])
    func failedDismissalKeepsRecovery(upload: Bool) async throws {
        let backing = MockBackend()
        let original = try await backing.save(draft: Draft(
            id: UUID().uuidString, subject: "Recovered", htmlBody: "<strong>Body</strong>"
        ))
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: upload ? .failUpload : .fail)
        let harness = try Harness(backend: backend, original: original, recovery: true)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        let before = try #require(harness.storedRecovery)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        defer { if upload { try? FileManager.default.removeItem(at: file) } }
        if upload {
            try Data("Keep file".utf8).write(to: file)
            await mounted.importAttachments(from: [file])
            harness.host?.layoutSubtreeIfNeeded()
            #expect(!mounted.handleMacCloseRequest(.window))
            await harness.render { mounted.hasFailedAttachment || harness.closeCount > 0 }
            #expect(harness.closeCount == 0)
            #expect(mounted.hasFailedAttachment)
            #expect(harness.storedRecovery?.remoteID != before.remoteID)
        }
        mounted.close(savingWhileBusy: true)
        await harness.render { !mounted.isDismissalSaveInFlight }
        harness.host?.rootView = AnyView(EmptyView())
        harness.host?.layoutSubtreeIfNeeded()
        let retained = try #require(harness.storedRecovery)
        let restored = try await ComposeDraftRestoration.resolveRecovery(
            snapshot: retained, backend: backend, sourceID: nil
        )
        #expect(restored.draft.id == original.id)
        #expect(restored.draft.htmlBody == original.htmlBody)
        // A file that failed to upload no longer holds the text back: the
        // teardown saves the text again before it reports the file.
        #expect(await backend.saveAttemptCount() == (upload ? 2 : 1))
        #expect(harness.completions.isEmpty)
    }

    @Test("a window close waits for its save: a failed one keeps the edits on screen and closing again retries")
    func failedWindowCloseStaysOpenAndRetries() async throws {
        let backing = MockBackend()
        let original = try await backing.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Offline close",
            htmlBody: "<strong>Body</strong>"
        ))
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failFirstSaves(1))
        let harness = try Harness(backend: backend, original: original, recovery: true)
        defer { harness.dispose() }
        try await harness.prepare()
        let editor = try #require(harness.editor)
        let mounted = try #require(harness.mounted)
        let end = (editor.string as NSString).length
        editor.insertText(" typed since autosave", replacementRange: NSRange(location: end, length: 0))
        await harness.render { mounted.flushedDismissalState().isDirty }

        #expect(!mounted.handleMacCloseRequest(.window), "the window stays open while its draft is saved")
        await harness.render { mounted.currentErrorMessage != nil }
        #expect(mounted.currentErrorMessage != nil)
        #expect(harness.closeCount == 0)
        #expect(harness.editor?.string.hasSuffix("typed since autosave") == true)
        #expect(harness.storedRecovery != nil)

        #expect(!mounted.handleMacCloseRequest(.window))
        await harness.render { harness.closeCount == 1 }
        #expect(harness.closeCount == 1)
        #expect(harness.completions.count == 1)
        #expect(harness.storedRecovery == nil)
        let saved = try #require(await backing.draft(for: original.remoteID ?? original.id))
        #expect(saved.id == original.id)
        #expect(saved.htmlBody.contains("typed since autosave"))
        #expect(await backend.saveAttemptCount() == 2)
    }

    @Test("an offline window close ends once the account keeps the draft on this device, but not with a file left to upload",
          arguments: [false, true])
    func windowCloseAcceptsCopyOnThisDevice(hasUnsentFile: Bool) async throws {
        let backing = MockBackend()
        let original = try await backing.save(draft: Draft(
            id: UUID().uuidString, subject: "Offline close", htmlBody: "<strong>Body</strong>"
        ))
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failKeepingCopy)
        let harness = try Harness(backend: backend, original: original, recovery: true)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        defer { if hasUnsentFile { try? FileManager.default.removeItem(at: file) } }
        if hasUnsentFile {
            try Data("Only in the editor".utf8).write(to: file)
            await mounted.importAttachments(from: [file])
            harness.host?.layoutSubtreeIfNeeded()
        }

        #expect(!mounted.handleMacCloseRequest(.window))
        await harness.render { harness.closeCount > 0 || mounted.currentErrorMessage != nil }
        #expect(harness.closeCount == (hasUnsentFile ? 0 : 1))
        #expect((mounted.currentErrorMessage != nil) == hasUnsentFile)
        #expect((harness.storedRecovery != nil) == hasUnsentFile)
        guard !hasUnsentFile else { return }
        guard case .keptDraftOnDevice(let kept)? = harness.completions.first else {
            Issue.record("Expected a notice that the draft is only on this device")
            return
        }
        #expect(kept.id == original.id)
    }

    @Test("the main window closing during a window close's save keeps the recovery record when that save fails")
    func teardownDuringFailingWindowCloseKeepsRecovery() async throws {
        let backing = MockBackend()
        let original = try await backing.save(draft: Draft(
            id: UUID().uuidString, subject: "Recovered", htmlBody: "<strong>Body</strong>"
        ))
        let backend = NormalizingDraftSaveBackend(backing: backing, behavior: .failSlowly)
        let harness = try Harness(backend: backend, original: original, recovery: true)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        let save = Task { await mounted.saveDraft(isClosing: true) }
        await harness.render { mounted.isDismissalSaveInFlight }
        #expect(!mounted.handleMacCloseRequest(.teardown), "the save under way is left to finish")
        harness.host?.rootView = AnyView(EmptyView())
        harness.host?.layoutSubtreeIfNeeded()
        await save.value
        #expect(harness.storedRecovery != nil)
        #expect(harness.completions.isEmpty)
    }

    @Test("closing a mounted composer uploads newly attached files with the dismissal draft save", arguments: [false, true])
    func dismissalCloseUploadsPendingAttachments(window: Bool) async throws {
        let backend = MockBackend()
        let mailbox = try await backend.currentMailbox()
        let source = backend.sourceID(for: mailbox)
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Dismissal attachment",
            htmlBody: "<strong>Body</strong>"
        ), sourceID: source)

        let payload = Data("dismissal attachment bytes".utf8)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("dismissal-attach-\(UUID().uuidString).txt")
        try payload.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let harness = try Harness(backend: backend, original: original, sourceID: source)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        await mounted.importAttachments(from: [tempURL])
        harness.host?.layoutSubtreeIfNeeded()

        if window {
            #expect(!mounted.handleMacCloseRequest(.window))
        } else {
            mounted.close()
            #expect(mounted.isDismissalSaveInFlight)
        }
        await harness.render { !harness.completions.isEmpty && harness.closeCount == 1 }
        #expect(!harness.completions.isEmpty)
        #expect(harness.closeCount == 1)

        let saved = try #require(await backend.draft(for: original.remoteID ?? original.id, sourceID: source))
        #expect(saved.attachmentIDs.count == 1)
        let localAttachments = try await backend.localDraftAttachments(for: saved, sourceID: source)
        #expect(localAttachments.count == 1)
        #expect(localAttachments.first?.filename == tempURL.lastPathComponent)
        #expect(localAttachments.first?.data == payload)

        let reopened = try await ComposeDraftRestoration.resolveExisting(
            draft: saved,
            backend: backend,
            sourceID: source
        )
        #expect(reopened.attachments.map(\.data) == [payload])
        #expect(reopened.draft.htmlBody == "<strong>Body</strong>")
    }

    // MARK: - Signing in again while a composer is open

    /// What the composer does after the account was signed in again.
    enum StepAfterSignIn: CaseIterable, Sendable {
        case save, autosave, send, close
    }

    private static let text = Data("Separate file".utf8)
    private static let photo = ComposeRichTextV2Tests.minimalPNG

    /// A draft with a file and an inline image, saved by the first session of an account.
    private static func draftWithFiles(on backend: any MailBackend) async throws -> Draft {
        let id = UUID().uuidString
        let file = try await backend.uploadAttachment(draftID: id, data: text, filename: "note.txt", mimeType: "text/plain")
        let inline = try await backend.stageInlineAttachment(
            draftID: id, contentID: "photo@brev.inline", filename: "photo.png", mimeType: "image/png", data: photo
        )
        return try await backend.save(draft: Draft(
            id: id,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Two files",
            htmlBody: "Photo <img src=\"cid:photo@brev.inline\">",
            attachmentIDs: [file, inline]
        ))
    }

    @Test("an open composer stages its files again only when the account no longer has them",
          arguments: StepAfterSignIn.allCases, [false, true])
    func signingInAgainKeepsFilesOfAnOpenComposer(step: StepAfterSignIn, keepsFilesOnDisk: Bool) async throws {
        let server = MockBackend()
        let filesOnDisk = ComposeStagedFiles()
        let expired = NormalizingDraftSaveBackend(backing: server, behavior: .normal, files: filesOnDisk)
        let original = try await Self.draftWithFiles(on: expired)
        let attachments = try await server.localDraftAttachments(for: original)
        let sessions = ComposeAccountSessions(current: expired)
        let harness = try Harness(
            backend: expired, original: original, attachments: attachments, currentBackend: { sessions.current }
        )
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)

        let files = keepsFilesOnDisk ? filesOnDisk : ComposeStagedFiles()
        let renewed = NormalizingDraftSaveBackend(backing: server, behavior: .normal, files: files)
        let stagedBefore = await files.stagedCount
        sessions.current = renewed
        switch step {
        case .save: await mounted.saveDraft()
        case .autosave: await mounted.autoSaveDraftAfterInactivity()
        case .send: await mounted.send()
        case .close:
            mounted.close()
            await harness.render { !harness.completions.isEmpty }
        }
        // A second save must not stage them once more.
        if step == .autosave { await mounted.saveDraft() }

        #expect(await files.stagedCount - stagedBefore == (keepsFilesOnDisk ? 0 : 2))
        if step == .send {
            let (sent, result, _, _) = try #require(harness.acceptedSends.first)
            #expect(sent.attachmentIDs.count == 2)
            #expect(await files.has(sent.attachmentIDs))
            let body = try await server.body(for: #require(result.sentMessageID))
            #expect(body.attachments.map(\.name) == ["note.txt", "photo.png"])
        } else {
            let saved = try #require(await server.draft(for: original.id))
            #expect(await files.has(saved.attachmentIDs))
            #expect(try await server.localDraftAttachments(for: saved).map(\.data) == [Self.text, Self.photo])
        }
    }

    @Test("a send that failed because the sign-in expired includes its file after signing in again")
    func sendAfterSigningInAgainIncludesTheUploadedFile() async throws {
        let server = MockBackend()
        let expired = NormalizingDraftSaveBackend(backing: server, behavior: .failSend, files: ComposeStagedFiles())
        let original = try await expired.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "One file",
            htmlBody: "Body"
        ))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Self.text.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let sessions = ComposeAccountSessions(current: expired)
        let harness = try Harness(backend: expired, original: original, currentBackend: { sessions.current })
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        await mounted.importAttachments(from: [url])
        await mounted.send()
        #expect(harness.acceptedSends.isEmpty)
        #expect(harness.closeCount == 0)

        let files = ComposeStagedFiles()
        sessions.current = NormalizingDraftSaveBackend(backing: server, behavior: .normal, files: files)
        await mounted.send()

        #expect(await files.stagedCount == 1)
        let result = try #require(harness.acceptedSends.first?.1)
        let body = try await server.body(for: #require(result.sentMessageID))
        #expect(body.attachments.map(\.name) == [url.lastPathComponent])
    }

    @Test("a file the account keeps losing stops the save with a clear message", arguments: [false, true])
    func repeatedlyMissingFileStops(sends: Bool) async throws {
        let server = MockBackend()
        let first = NormalizingDraftSaveBackend(backing: server, behavior: .normal, files: ComposeStagedFiles())
        let original = try await Self.draftWithFiles(on: first)
        let attachments = try await server.localDraftAttachments(for: original)
        let files = ComposeStagedFiles(isForgetful: true)
        let forgetful = NormalizingDraftSaveBackend(backing: server, behavior: .normal, files: files)
        let harness = try Harness(backend: forgetful, original: original, attachments: attachments)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)

        if sends { await mounted.send() } else { await mounted.saveDraft() }

        #expect(await files.stagedCount == 1)
        #expect(harness.completions.isEmpty)
        #expect(harness.closeCount == 0)
        #expect(mounted.errorMessage?.contains("no longer on this device") == true)
        #expect(try await server.draft(for: original.id) == original)
    }

    private enum DraftSaveFailure: Error {
        case failed
    }

    /// What an account has of a draft when its Send stops because another app deleted the server draft.
    enum CopyAfterStoppedSend: CaseIterable, Sendable {
        /// JMAP keeps none.
        case none
        /// Gmail and Microsoft 365 keep the text on this device, without the server ID.
        case onThisDevice
        /// JMAP asks its server, which cannot be reached any more.
        case unreadable
        /// The same, but the server does not answer at all.
        case unanswered

        static let error = MailBackendError.backendSpecific(message: "Another app deleted this draft. Check Sent.")
    }

    private final class NormalizingDraftSaveBackend: MailBackend, ScheduledSendManaging, @unchecked Sendable {
        enum Behavior: Equatable {
            case normal
            /// The sign-in expired after the draft was saved.
            case failSend
            case stripIntentFromResponse
            case failUpload
            case fail
            case failSlowly
            /// Offline, but every save and send waits until the test opens the gate.
            case failThroughGate(ComposeWriteGate)
            /// Every save waits until the test opens the gate.
            case saveThroughGate(ComposeWriteGate)
            /// Offline, but the account keeps the draft on this device and lists it in Drafts.
            case failKeepingCopy
            /// Offline for this many saves, then back.
            case failFirstSaves(Int)
            /// Gives the draft a new server ID on every save, like IMAP and JMAP.
            case newServerIDs
            /// Keeps the draft and says why.
            case refuseDiscard(MailBackendError)
            /// Stores the first save or send on this device and then fails, like an account whose upload
            /// breaks off. Every later one fails before it stores anything.
            case storeOnceThenFail
            /// The same, but the connection is back for every save after the first one.
            case storeOnceThenRecover
            /// Only this save fails, after or before the account stored it on this device.
            case failSave(Int, storesIt: Bool)
            /// Another app deleted the server draft, so every send stops.
            case stopSend(leaving: CopyAfterStoppedSend)

            static func == (lhs: Self, rhs: Self) -> Bool { "\(lhs)" == "\(rhs)" }
        }

        private let backing: MockBackend
        private let behavior: Behavior
        private let saveAttempts = ComposeSendAttemptCounter()
        private let lateAnswers = ComposeSendAttemptCounter()
        private let keptCopy = ComposeKeptDraft()
        private let discards = ComposeDiscardLog()
        /// Set when a test needs the account to know which staged files it still has.
        private let files: ComposeStagedFiles?
        /// The full text of any message, for a reply or forward.
        private let quotedText: String?
        private let signature: String?
        /// The files of any message, for a reply or forward.
        private let originalFiles: ComposeOriginalFiles?
        /// The signature and the full text wait here.
        private let arrival: ComposeWriteGate?
        /// The only addresses the account sends from. `nil` for an account that uses its own.
        private let senders: ComposeSenderList?

        var account: BrevAccount { backing.account }
        var capabilities: BackendCapabilities { backing.capabilities }
        var extendedCapabilities: BackendExtendedCapabilities { backing.extendedCapabilities }

        init(
            backing: MockBackend, behavior: Behavior, files: ComposeStagedFiles? = nil,
            quotedText: String? = nil, signature: String? = nil, originalFiles: ComposeOriginalFiles? = nil,
            arrival: ComposeWriteGate? = nil, senders: ComposeSenderList? = nil
        ) {
            self.backing = backing
            self.behavior = behavior
            self.files = files
            self.quotedText = quotedText
            self.signature = signature
            self.originalFiles = originalFiles
            self.arrival = arrival
            self.senders = senders
        }

        func listAliases() async throws -> [ServerAlias] { await senders?.known ?? [] }

        func fallbackIdentityID() async -> String? { await senders?.known.first?.id }

        func listServerSignatures() async throws -> [ServerSignature] {
            await arrival?.pass()
            guard let signature else { return [] }
            return [ServerSignature(id: "sender@example.invalid", name: "Work", body: signature, isDefault: true)]
        }

        func connect() async throws { try await backing.connect() }
        func disconnect() async { await backing.disconnect() }
        func folders() async throws -> [Folder] { try await backing.folders() }
        func refresh(folder: Folder) async throws { try await backing.refresh(folder: folder) }
        func messages(in folder: Folder, pageToken: String?) async throws -> (
            headers: [MessageHeader],
            nextPageToken: String?
        ) {
            try await backing.messages(in: folder, pageToken: pageToken)
        }

        func body(for messageID: String) async throws -> MessageBody {
            await arrival?.pass()
            if let quotedText {
                return try await MessageBody(
                    messageID: messageID, plainText: quotedText, attachments: originalFiles?.list() ?? []
                )
            }
            return try await backing.body(for: messageID)
        }

        func downloadAttachment(_ attachment: BrevBackend.Attachment) async throws -> Data {
            guard let originalFiles else { return try await backing.downloadAttachment(attachment) }
            return try await originalFiles.download(attachment)
        }

        func setRead(_ isRead: Bool, for messageIDs: [String]) async throws {
            try await backing.setRead(isRead, for: messageIDs)
        }

        func setFlagged(_ isFlagged: Bool, for messageIDs: [String]) async throws {
            try await backing.setFlagged(isFlagged, for: messageIDs)
        }

        func move(messageIDs: [String], to folder: Folder) async throws {
            try await backing.move(messageIDs: messageIDs, to: folder)
        }

        func delete(messageIDs: [String]) async throws { try await backing.delete(messageIDs: messageIDs) }

        func save(draft: Draft) async throws -> Draft {
            await saveAttempts.record()
            return try await normalizedSave(draft) { try await backing.save(draft: $0) }
        }

        func keepsLocalCopy(of draft: Draft) async -> Bool { await keptCopy.draft == draft }

        func draft(for messageID: String) async throws -> Draft? {
            if let stored = try await backing.draft(for: messageID) { return stored }
            switch behavior {
            case .stopSend(leaving: .onThisDevice): return await keptCopy.draft
            case .stopSend(leaving: .unreadable): throw MailBackendError.network(underlying: "Offline")
            case .stopSend(leaving: .unanswered):
                // Whoever gives up waiting cancels this, so it is only recorded for a send that waited to the end.
                try await Task.sleep(for: .seconds(60))
                await lateAnswers.record()
            default: break
            }
            return nil
        }

        func uploadAttachment(draftID: String, data: Data, filename: String, mimeType: String) async throws -> String {
            if behavior == .failUpload { throw DraftSaveFailure.failed }
            let id = try await backing.uploadAttachment(draftID: draftID, data: data, filename: filename, mimeType: mimeType)
            await files?.stage(id)
            return id
        }

        func stageInlineAttachment(
            draftID: String, contentID: String, filename: String, mimeType: String, data: Data
        ) async throws -> String {
            let id = try await backing.stageInlineAttachment(
                draftID: draftID, contentID: contentID, filename: filename, mimeType: mimeType, data: data
            )
            await files?.stage(id)
            return id
        }

        func discard(draftID: String) async throws { try await backing.discard(draftID: draftID) }

        func discard(draftID: String, confirmedRemoteID: String?, sourceID: MailSourceID?) async throws {
            await discards.record("\(draftID) \(confirmedRemoteID ?? "-")")
            if case .refuseDiscard(let error) = behavior { throw error }
            try await backing.discard(draftID: draftID, confirmedRemoteID: confirmedRemoteID, sourceID: sourceID)
        }

        func recordedDiscards() async -> [String] { await discards.entries }

        func send(draft: Draft) async throws -> SendResult {
            if behavior == .failSend { throw MailBackendError.authenticationRequired }
            if let senders { try await senders.require(draft.identityID) }
            if case .stopSend = behavior {
                try await backing.discard(draftID: draft.id)
                var copy = draft
                copy.remoteID = nil
                await keptCopy.keep(copy)
                throw CopyAfterStoppedSend.error
            }
            try await files?.requireAll(of: draft)
            if case .failThroughGate(let gate) = behavior {
                await saveAttempts.record()
                await gate.pass()
                throw DraftSaveFailure.failed
            }
            if behavior == .storeOnceThenFail || behavior == .storeOnceThenRecover {
                await saveAttempts.record()
                _ = try await backing.save(draft: draft)
                throw DraftSaveFailure.failed
            }
            return try await backing.send(draft: draft)
        }

        func search(_ query: SearchQuery) async throws -> [MessageHeader] { try await backing.search(query) }

        func calendarEvent(from attachmentID: String) async throws -> CalendarEvent {
            try await backing.calendarEvent(from: attachmentID)
        }

        func replyToCalendarInvite(messageID: String, response: AttendeeState) async throws {
            try await backing.replyToCalendarInvite(messageID: messageID, response: response)
        }

        func subscribeToChanges() -> AsyncStream<MailEvent> { backing.subscribeToChanges() }

        func save(draft: Draft, sourceID: MailSourceID) async throws -> Draft {
            await saveAttempts.record()
            return try await normalizedSave(draft) { try await backing.save(draft: $0, sourceID: sourceID) }
        }

        func saveAttemptCount() async -> Int { await saveAttempts.count() }

        func lateAnswerCount() async -> Int { await lateAnswers.count() }

        func draft(for messageID: String, sourceID: MailSourceID) async throws -> Draft? {
            try await backing.draft(for: messageID, sourceID: sourceID)
        }

        func send(draft: Draft, sourceID: MailSourceID) async throws -> SendResult {
            try await backing.send(draft: draft, sourceID: sourceID)
        }

        func pendingScheduledSends() -> [PendingScheduledSend] { [] }

        func deliverDueScheduledSends() async {}

        func extensionService<Service>(_ type: Service.Type) -> Service? {
            if ObjectIdentifier(type) == ObjectIdentifier(ScheduledSendManaging.self) { return self as? Service }
            return backing.extensionService(type)
        }

        private func normalizedSave(
            _ draft: Draft,
            save: (Draft) async throws -> Draft
        ) async throws -> Draft {
            guard behavior != .fail else { throw DraftSaveFailure.failed }
            try await files?.requireAll(of: draft)
            if behavior == .failKeepingCopy {
                await keptCopy.keep(draft)
                throw DraftSaveFailure.failed
            }
            if behavior == .failSlowly {
                try await Task.sleep(for: .milliseconds(300))
                throw DraftSaveFailure.failed
            }
            if case .failThroughGate(let gate) = behavior {
                await gate.pass()
                throw DraftSaveFailure.failed
            }
            if case .saveThroughGate(let gate) = behavior { await gate.pass() }
            if case .failFirstSaves(let count) = behavior, await saveAttempts.count() <= count {
                throw DraftSaveFailure.failed
            }
            if behavior == .storeOnceThenFail {
                if await saveAttempts.count() == 1 { _ = try await save(draft) }
                throw DraftSaveFailure.failed
            }
            if behavior == .storeOnceThenRecover, await saveAttempts.count() == 1 {
                _ = try await save(draft)
                throw DraftSaveFailure.failed
            }
            if case .failSave(let number, let storesIt) = behavior, await saveAttempts.count() == number {
                if storesIt { _ = try await save(draft) }
                throw DraftSaveFailure.failed
            }
            var replacement = draft
            if behavior == .failUpload || behavior == .newServerIDs { replacement.remoteID = UUID().uuidString }
            var saved = try await save(replacement)
            if behavior == .stripIntentFromResponse {
                saved.scheduledFor = nil
                saved.followUpRequest = nil
            }
            return saved
        }
    }

    private actor ComposeDraftSendProbe {
        private var sentDraft: Draft?
        private var sourceID: MailSourceID?
        private var saveAttemptsBeforeSend = 0

        func record(draft: Draft, sourceID: MailSourceID?, saveAttemptsBeforeSend: Int) {
            sentDraft = draft
            self.sourceID = sourceID
            self.saveAttemptsBeforeSend = saveAttemptsBeforeSend
        }

        func snapshot() -> (sentDraft: Draft?, sourceID: MailSourceID?, saveAttemptsBeforeSend: Int) {
            (sentDraft, sourceID, saveAttemptsBeforeSend)
        }
    }

    @MainActor
    private final class Harness {
        var mounted: ComposeView?
        var host: NSHostingView<AnyView>?
        var closeCount = 0
        var completions: [ComposeCompletion] = []
        var acceptedSends: [(Draft, SendResult, MailSourceID?, ObjectIdentifier)] = []
        private let defaultsName = "ComposeDraftPreservationTests.\(UUID().uuidString)"
        private let defaults: UserDefaults
        private let accountID: String
        private let sourceID: MailSourceID?

        var storedRecovery: ComposeDraftRecoverySnapshot? {
            ComposeDraftRecoveryStore.load(accountID: accountID, sourceID: sourceID, defaults: defaults)
        }

        init(
            backend: any MailBackend,
            original: Draft? = nil,
            recovery: Bool = false,
            prefill: ComposePrefill? = nil,
            format: String = "richText",
            signatureContext: ComposeSignatureContext? = nil,
            replyingTo: MessageHeader? = nil,
            forwardingFrom: MessageHeader? = nil,
            sourceID: MailSourceID? = nil,
            attachments: [MIMEMessageAttachment] = [],
            isServerSourced: Bool = false,
            sharedDefaults: UserDefaults? = nil,
            openDrafts: ComposeOpenDrafts? = nil,
            currentBackend: (@MainActor () -> any MailBackend)? = nil
        ) throws {
            if let sharedDefaults {
                defaults = sharedDefaults
            } else {
                defaults = try #require(UserDefaults(suiteName: defaultsName))
            }
            accountID = backend.account.id
            self.sourceID = sourceID
            defaults.set(format, forKey: "compose.messageFormat")
            if recovery,
               ComposeDraftRecoveryStore.load(accountID: accountID, sourceID: sourceID, defaults: defaults) == nil,
               let snapshot = original.flatMap(ComposeDraftRecoverySnapshot.recoverableNewMessageDraft) {
                ComposeDraftRecoveryStore.save(snapshot, accountID: accountID, sourceID: sourceID, defaults: defaults)
            }
            var view = ComposeView(
                backend: backend,
                sourceID: sourceID,
                from: Correspondent(email: "sender@example.invalid"),
                senderOptions: [],
                backendForSenderSource: { _ in currentBackend?() ?? backend },
                replyingTo: replyingTo,
                forwardingFrom: forwardingFrom,
                prefill: prefill,
                recoveredDraft: recovery ? storedRecovery : nil,
                existingDraft: recovery ? nil : original,
                existingDraftAttachments: attachments,
                existingDraftIsServerSourced: isServerSourced,
                signatureContext: signatureContext,
                recoveryDefaults: defaults,
                openDrafts: openDrafts ?? ComposeOpenDrafts(),
                onClose: { [weak self] in self?.closeCount += 1 },
                onAcceptedSend: { [weak self] draft, result, sourceID, sendBackend in
                    self?.acceptedSends.append((draft, result, sourceID, ObjectIdentifier(sendBackend as AnyObject)))
                },
                onCompletion: { [weak self] completion, _ in
                    guard let self else { return }
                    completions.append(completion)
                    updateComposeDraftRecovery(for: completion, accountID: accountID, sourceID: sourceID, defaults: defaults)
                }
            )
            view.inspection = { [weak self] in self?.mounted = $0 }
            host = NSHostingView(rootView: AnyView(view.brevPreferenceStore(defaults)))
            host?.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
            host?.layoutSubtreeIfNeeded()
        }

        func prepare() async throws {
            let mounted = try #require(mounted)
            await mounted.restoreDraftIfNeeded()
            host?.layoutSubtreeIfNeeded()
        }

        /// Lays out until `condition` holds. macOS 15 can apply a SwiftUI state
        /// change after the current pass, so one layout does not prove a render.
        func render(until condition: () -> Bool) async {
            for _ in 0 ..< 500 {
                host?.layoutSubtreeIfNeeded()
                if condition() { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }

        var editor: ComposeRichTextView? {
            guard let host else { return nil }
            return Self.editor(in: host)
        }

        private static func editor(in view: NSView) -> ComposeRichTextView? {
            if let editor = view as? ComposeRichTextView { return editor }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }

        func dispose(removeDefaults: Bool = true) {
            host?.rootView = AnyView(EmptyView())
            host?.layoutSubtreeIfNeeded()
            host = nil
            mounted = nil
            if removeDefaults {
                defaults.removePersistentDomain(forName: defaultsName)
            }
        }
    }
}

private enum MockComposeSendFailure: Error {
    case failed
}

private actor ComposeWriteGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }

    /// Lets the first one through that waits here. The gate stays closed.
    func letOnePass() {
        guard !waiting.isEmpty else { return }
        waiting.removeFirst().resume()
    }

    func waitForVisitor() async {
        for _ in 0 ..< 500 where waiting.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// The files of the message that is forwarded. A name in `broken` does not load.
private actor ComposeOriginalFiles {
    private let files: [(attachment: BrevBackend.Attachment, bytes: Data)]
    private let gate: ComposeWriteGate?
    private(set) var broken: Set<String>
    /// The name of the message itself in `broken`.
    static let message = "message"
    private(set) var downloads: [String] = []
    private(set) var listCount = 0

    init(_ names: [String], broken: Set<String> = [], gate: ComposeWriteGate? = nil) {
        files = names.enumerated().map { index, name in
            let bytes = Data("bytes of \(name)".utf8)
            return (
                BrevBackend.Attachment(
                    id: "file-\(index)", name: name, mimeType: name.hasSuffix(".png") ? "image/png" : "application/pdf",
                    sizeBytes: bytes.count, isInline: name.hasSuffix(".png"), contentID: name.hasSuffix(".png") ? "cid" : nil
                ),
                bytes
            )
        }
        self.broken = broken
        self.gate = gate
    }

    func repair() { broken = [] }

    func list() throws -> [BrevBackend.Attachment] {
        listCount += 1
        if broken.contains(Self.message) { throw MailBackendError.network(underlying: "Offline") }
        return files.map(\.attachment)
    }

    func download(_ attachment: BrevBackend.Attachment) async throws -> Data {
        downloads.append(attachment.name)
        await gate?.pass()
        guard !broken.contains(attachment.name), let file = files.first(where: { $0.attachment.id == attachment.id })
        else { throw MailBackendError.network(underlying: "Offline") }
        return file.bytes
    }
}

/// The addresses an account may send from. Like JMAP, it asks its server again before it refuses one.
private actor ComposeSenderList {
    private let senders: [ServerAlias]
    private var isKnown: Bool

    var known: [ServerAlias] { isKnown ? senders : [] }

    init(_ senders: [ServerAlias], isKnown: Bool = true) {
        self.senders = senders
        self.isKnown = isKnown
    }

    func require(_ id: String?) throws {
        isKnown = true
        guard senders.contains(where: { $0.id == id }) else { throw DraftValidationError.senderUnavailable }
    }
}

private actor ComposeKeptDraft {
    private(set) var draft: Draft?

    func keep(_ draft: Draft) {
        self.draft = draft
    }
}

/// The account object in use. Signing in again replaces it while a composer stays open.
@MainActor
private final class ComposeAccountSessions {
    var current: any MailBackend

    init(current: any MailBackend) {
        self.current = current
    }
}

/// The staged files one account object has. Like Gmail, IMAP and JMAP, it names the first missing one.
private actor ComposeStagedFiles {
    private var ids: Set<String> = []
    private let isForgetful: Bool
    private(set) var stagedCount = 0

    init(isForgetful: Bool = false) {
        self.isForgetful = isForgetful
    }

    func stage(_ id: String) {
        stagedCount += 1
        if !isForgetful { ids.insert(id) }
    }

    func has(_ ids: [String]) -> Bool { self.ids.isSuperset(of: ids) }

    func requireAll(of draft: Draft) throws {
        if let missing = draft.attachmentIDs.first(where: { !ids.contains($0) }) {
            throw MailBackendError.notFound(id: missing)
        }
    }
}

private actor ComposeDiscardLog {
    private(set) var entries: [String] = []

    func record(_ entry: String) {
        entries.append(entry)
    }
}

private actor ComposeSendAttemptCounter {
    private var attempts = 0

    func record() {
        attempts += 1
    }

    func count() -> Int {
        attempts
    }
}
#endif
