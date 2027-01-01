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

#if os(iOS)
@testable import BrevBackend
import BrevDesign
@testable import BrevMail
import SwiftUI
import Testing
import UIKit

@Suite("Compose draft preservation on iOS", .serialized)
@MainActor
struct ComposeDraftPreservationIOSTests {
    @Test("leaving Brev saves edits once as one draft, and an untouched compose not at all")
    func backgroundSavesEditsOnce() async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Background",
            htmlBody: "<strong>Hello</strong>"
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        await harness.render { harness.editor != nil }
        let editor = try #require(harness.editor)

        await harness.visitBackground()
        #expect(harness.completions.isEmpty)
        #expect(harness.backgroundTasks.begun == 0)

        for (count, text) in ["typed before Home", "typed on return"].enumerated() {
            editor.selectedRange = NSRange(location: (editor.text as NSString).length, length: 0)
            editor.insertText(" \(text)")
            await harness.render { harness.mounted?.flushedDismissalState().isDirty == true }
            await harness.visitBackground()
            #expect(harness.completions.count == count + 1)
            // Leaving again without edits writes nothing.
            await harness.visitBackground()
            #expect(harness.completions.count == count + 1)
            let saved = try #require(await backend.draft(for: original.remoteID ?? original.id))
            #expect(saved.id == original.id)
            #expect(saved.htmlBody.contains(text))
        }
        #expect(harness.backgroundTasks.begun == 2)
        #expect(harness.backgroundTasks.ended == 2)
        #expect(harness.closeCount == 0)
        let drafts = try #require(await backend.folders().first { $0.role == .drafts })
        #expect(try await backend.messages(in: drafts, pageToken: nil).0.filter { $0.subject == "Background" }.count == 1)
    }

    @Test("leaving Brev during the undo-send countdown keeps one draft, sends nothing and says so")
    func backgroundStopsUndoSendCountdown() async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Countdown \(UUID().uuidString)",
            htmlBody: "<strong>Hello</strong>"
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        await harness.render { harness.editor != nil }
        let editor = try #require(harness.editor)
        editor.selectedRange = NSRange(location: (editor.text as NSString).length, length: 0)
        editor.insertText(" sent then Home")
        await harness.render { harness.mounted?.flushedDismissalState().isDirty == true }
        let mounted = try #require(harness.mounted)
        mounted.performSendButtonAction()
        await harness.render { mounted.flushedDismissalState().isUndoSendPending }
        #expect(mounted.flushedDismissalState().isUndoSendPending)

        await harness.visitBackground()
        #expect(!mounted.flushedDismissalState().isUndoSendPending)
        #expect(mounted.currentRecoveryNotice == .sendStoppedInBackground)
        #expect(harness.closeCount == 0)
        let saved = try #require(await backend.draft(for: original.remoteID ?? original.id))
        #expect(saved.htmlBody.contains("sent then Home"))
        let sent = try #require(await backend.folders().first { $0.role == .sent })
        #expect(try await !backend.messages(in: sent, pageToken: nil).0.contains { $0.subject == original.subject })
    }

    @Test("clearing Send Later alone blocks a swipe and saves the rest of the rich draft intact")
    func clearScheduleBeforeClosing() async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            subject: "Schedule",
            htmlBody: "<strong>Hello</strong>",
            scheduledFor: Date(timeIntervalSince1970: 2_100_000_000),
            securityMode: .signAndEncrypt
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        #expect(ComposeDismissalPolicy.decision(for: mounted.flushedDismissalState()) == .closeNow)

        mounted.clearScheduledSendDate()
        let state = mounted.flushedDismissalState()
        #expect(ComposeDismissalPolicy.decision(for: state) == .askDeleteOrSave)
        #expect(ComposeDismissalPolicy.blocksInteractiveDismissal(for: state))
        await mounted.saveDraft()
        var expected = original
        expected.scheduledFor = nil
        #expect(try await backend.draft(for: original.remoteID ?? original.id) == expected)
    }

    @Test("Immediate Cancel and swipe protect a formatting-only edit")
    func formattingOnlyDismissal() async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(id: UUID().uuidString, subject: "Formatting", htmlBody: "Hello"))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let mounted = try #require(harness.mounted)
        let native = try #require(harness.editor)
        let target = try #require(native.delegate as? ComposeIOSRichTextTarget)
        let controller = UIPresentationController(presentedViewController: UIViewController(), presenting: nil)
        var attempted: ComposeDismissalDecision?
        let proxy = ComposeDismissAttemptObserver.DelegateProxy(
            original: nil,
            shouldDismiss: { !ComposeDismissalPolicy.blocksInteractiveDismissal(for: mounted.flushedDismissalState()) },
            onAttempt: { attempted = ComposeDismissalPolicy.decision(forAttemptedSwipeWith: mounted.flushedDismissalState()) }
        )
        #expect(proxy.presentationControllerShouldDismiss(controller))
        native.selectedRange = NSRange(location: 0, length: 5)
        target.toggleBold()
        // No layout or wait for the editor's debounced HTML before trying to close.
        #expect(!proxy.presentationControllerShouldDismiss(controller))
        proxy.presentationControllerDidAttemptToDismiss(controller)
        #expect(attempted == .askDeleteOrSave)
        #expect(ComposeDismissalPolicy.decision(for: mounted.flushedDismissalState()) == .askDeleteOrSave)
        #expect(harness.closeCount == 0)
        await mounted.saveDraft()
        let saved = try #require(await backend.draft(for: original.remoteID ?? original.id))
        #expect(saved.htmlBody == "<strong>Hello</strong>")
    }

    @Test(
        "actual serializer multiline output restores on iOS without rewriting HTML",
        arguments: [false, true], [false, true]
    )
    func serializedMultilineBody(recovery: Bool, autosave: Bool) async throws {
        let text = "Bold Italic Underline Link\n\nSecond paragraph"
        let baseFont = UIFont.systemFont(ofSize: 15)
        let authored = NSMutableAttributedString(string: text, attributes: [.font: baseFont])
        for (word, trait) in [("Bold", UIFontDescriptor.SymbolicTraits.traitBold), ("Italic", .traitItalic)] {
            authored.addAttribute(
                .font,
                value: Self.emphasizedFont(trait, base: baseFont),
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
        let original = try await backend.save(draft: Draft(id: UUID().uuidString, subject: "Serialized iOS", htmlBody: html))
        let harness = try Harness(backend: backend, original: original, recovery: recovery)
        defer { harness.dispose() }
        try await harness.prepare()
        let native = try #require(harness.editor)
        #expect(native.text == text)
        if autosave {
            await harness.mounted?.autoSaveDraftAfterInactivity()
        } else {
            await harness.mounted?.saveDraft()
        }
        #expect(try await backend.draft(for: original.remoteID ?? original.id) == original)
    }

    @Test(
        "hosted iOS existing and recovered drafts retain rich HTML through Save and autosave",
        arguments: [false, true], [false, true]
    )
    func noEditSave(recovery: Bool, autosave: Bool) async throws {
        let backend = MockBackend()
        let html = "<strong>Bold</strong> <em>Italic</em> <u>Underline</u> "
            + "<a href=\"https://example.invalid/help\">Link</a><br>Second paragraph"
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Rich draft iOS",
            htmlBody: html
        ))
        let harness = try Harness(backend: backend, original: original, recovery: recovery)
        defer { harness.dispose() }
        try await harness.prepare()
        let native = try #require(harness.editor)
        #expect(native.allowsEditingTextAttributes)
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

    @Test(
        "paragraphs, lists, nested emphasis/links and quoted lines reopen on iOS and save back unchanged",
        arguments: [
            (
                "<strong><em>Both</em></strong> and <strong><a href=\"https://example.invalid/doc\">Link</a></strong><br><br>Second",
                "Both and Link\n\nSecond"
            ),
            ("<ul><li>one</li><li>two</li></ul><div><br></div>after", "one\ntwo\n\nafter"),
            ("<ol><li>first</li><li>second</li></ol><div><br></div>tail", "first\nsecond\n\ntail"),
            (
                "Top<br>&gt; first <strong>and</strong> more<br><blockquote>second</blockquote>",
                "Top\n> first and more\n> second"
            ),
            ("<em>&gt; quoted line</em>", "> quoted line")
        ], [false, true]
    )
    func serializerRoundTripFixtures(fixture: (html: String, text: String), autosave: Bool) async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Round trip iOS",
            htmlBody: fixture.html
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let native = try #require(harness.editor)
        #expect(native.text == fixture.text)
        #expect(ComposeRichTextHTMLSerializer.html(from: native.attributedText) == fixture.html)
        if autosave {
            await harness.mounted?.autoSaveDraftAfterInactivity()
        } else {
            await harness.mounted?.saveDraft()
        }
        #expect(try await backend.draft(for: original.remoteID ?? original.id)?.htmlBody == fixture.html)
    }

    @Test("native iOS edit and Send retain restored rich semantics", arguments: [false, true], [false, true])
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
        let beforeLength = (native.text as NSString).length
        native.selectedRange = NSRange(location: beforeLength, length: 0)
        native.insertText(" edited")
        harness.layout()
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
        "iOS restart boundary preserves saved and crash-recovered rich drafts across separate sessions",
        arguments: [false, true]
    )
    func restartBoundaryPreservesRichDraft(editedBeforeRestart: Bool) async throws {
        let backend = MockBackend()
        let mailbox = try await backend.currentMailbox()
        let source = backend.sourceID(for: mailbox)
        let defaultsName = "ComposeDraftPreservationIOSTests.restart.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }

        let initialHTML = "<strong>Intro</strong> <em>note</em><ul><li>Alpha</li><li>Beta</li></ul><div><br></div>End"
        let saved = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Restart boundary iOS",
            htmlBody: initialHTML
        ), sourceID: source)

        // Session 1: open, optionally edit + autosave (simulating crash before explicit close).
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
            editor1.selectedRange = NSRange(location: (editor1.text as NSString).length, length: 0)
            editor1.insertText(" persisted")
            session1.layout()
            await session1.mounted?.autoSaveDraftAfterInactivity()
        } else {
            await session1.mounted?.autoSaveDraftAfterInactivity()
        }
        let afterSession1 = try #require(await backend.draft(for: saved.remoteID ?? saved.id, sourceID: source))
        let recoverySnapshot = try #require(
            ComposeDraftRecoveryStore.load(accountID: backend.account.id, sourceID: source, defaults: defaults)
        )
        #expect(recoverySnapshot.draftID == afterSession1.id)
        session1.dispose(removeDefaults: false)

        // Session 2 (fresh UIWindow/ComposeView after process restart): recover from store and resave.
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
            #expect(editor2.text.hasSuffix("End persisted"))
        } else {
            #expect(editor2.text == "Intro note\nAlpha\nBeta\n\nEnd")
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

    @Test("iOS signature and Unicode delta changes preserve restored mixed emphasis")
    func signatureAndUnicodePreserveBody() async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            subject: "Signature iOS",
            htmlBody: "<strong>Bold 🌱</strong> plain <em>Italic</em><br>End"
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()
        let native = try #require(harness.editor)
        for body in ["Sign 🌱", "Sign 🌿", "Sign e\u{301}", "Sign é"] {
            harness.mounted?.applySignatureSelection(ComposeSignatureOption(id: "signature", title: "Signature", body: body))
            await harness.render { native.text.hasSuffix(body) }
            let html = ComposeRichTextHTMLSerializer.html(from: native.attributedText)
            #expect(html.contains("<strong>Bold 🌱</strong>"))
            #expect(html.contains("<em>Italic</em>"))
            #expect(native.text.hasSuffix(body))
        }
        harness.mounted?.applySignatureSelection(nil)
        await harness.render { !native.text.contains("Sign") }
        await harness.mounted?.saveDraft()
        #expect(try await backend.draft(for: original.remoteID ?? original.id)?.htmlBody == original.htmlBody)
    }

    @Test(
        "iOS reopened drafts with nested, styled, Gmail and Outlook quotes preserve tail on no-edit Save and top edit",
        arguments: [false, true]
    )
    func preservedQuoteEditRoundTrip(send: Bool) async throws {
        let backend = MockBackend()
        let quoteTail = """
        <div class="gmail_quote"><div dir="ltr" class="gmail_attr">On Mon, Alice wrote:<br></div>\
        <blockquote class="gmail_quote" style="margin:0;border-left:1px solid #ccc">\
        <table><tr><td style="padding:4px">Nested webmail cell</td></tr></table>\
        </blockquote></div>
        """
        let originalHTML = "<strong>Thanks</strong> for sending<br><br>\(quoteTail)"
        let subject = "Re: iOS Preserved edit \(UUID().uuidString)"
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            threadID: "thread-ios-quote",
            inReplyToMessageID: "<parent-ios@example.invalid>",
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: subject,
            htmlBody: originalHTML
        ))
        let harness = try Harness(backend: backend, original: original)
        defer { harness.dispose() }
        try await harness.prepare()

        // No-edit Save preserves originalHTML byte-for-byte.
        let mounted = try #require(harness.mounted)
        await mounted.saveDraft()
        #expect(try await backend.draft(for: original.remoteID ?? original.id)?.htmlBody == originalHTML)

        // Edit top reply and verify quoted tail stays byte-for-byte intact.
        let native = try #require(harness.editor)
        await harness.render { native.isEditable }
        #expect(native.text == "Thanks for sending")
        native.selectedRange = NSRange(location: (native.text as NSString).length, length: 0)
        native.insertText(" this over!")
        harness.layout()

        let resultingHTML: String
        if send {
            await mounted.send(bypassingSendGuard: true)
            let sent = try #require(await backend.folders().first { $0.role == .sent })
            let header = try #require(await backend.messages(in: sent, pageToken: nil).0.first { $0.subject == subject })
            resultingHTML = try #require(await backend.body(for: header.id).html)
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

    @Test(
        "plain and empty controls remain editable on iOS",
        arguments: ["", "Plain &amp; escaped<br>Second line"],
        ["plainText", "richText"]
    )
    func plainAndEmpty(html: String, format: String) async throws {
        let backend = MockBackend()
        let original = try await backend.save(draft: Draft(id: UUID().uuidString, subject: "Control iOS", htmlBody: html))
        let harness = try Harness(backend: backend, original: original, format: format)
        defer { harness.dispose() }
        try await harness.prepare()
        let editor = try #require(harness.editor)
        let mounted = try #require(harness.mounted)
        await mounted.saveDraft()
        #expect(try await backend.draft(for: original.remoteID ?? original.id)?.htmlBody == html)

        // Save briefly disables the editor; typing before SwiftUI re-enables it is dropped.
        await harness.render { editor.isEditable }
        let expected = editor.text + "typed"
        #expect(Self.typeText("typed", at: NSRange(location: (editor.text as NSString).length, length: 0), in: editor))
        await harness.render { mounted.flushedDismissalState().isDirty }
        await mounted.saveDraft()
        harness.dispose()

        let saved = try #require(await backend.draft(for: original.remoteID ?? original.id))
        #expect(saved.htmlBody == html + "typed")
        let second = try Harness(backend: backend, original: saved, format: format)
        defer { second.dispose() }
        try await second.prepare()
        #expect(second.editor?.text == expected)
        await second.mounted?.saveDraft()
        #expect(try await backend.draft(for: saved.remoteID ?? saved.id) == saved)
    }

    @Test(
        "refused recovery on iOS opens a blank message and preserves the hint",
        arguments: ["stale", "missing", "list", "unowned"]
    )
    func refusedRecoveryFallsBack(kind: String) async throws {
        let backend = MockBackend()
        var hint = Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Recovery hint iOS",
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
        #expect(harness.editor?.text == "")
        #expect(harness.storedRecovery == before)
        await harness.mounted?.autoSaveDraftAfterInactivity()
        #expect(harness.completions.isEmpty)
        #expect(try await backend.draft(for: hint.remoteID ?? hint.id) == original)
    }

    @Test(
        "cancelling a pending restore on iOS writes nothing and keeps the recovery hint",
        arguments: ["close", "teardown", "task"], [false, true]
    )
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
        case "close": mounted.close()
        case "teardown": harness.removeComposer()
        default: task.cancel()
        }
        #expect(!mounted.isDismissalSaveInFlight)
        await backend.releaseLookup()
        await task.value
        harness.layout()
        #expect(harness.editor == nil)
        #expect(harness.closeCount == (path == "close" ? 1 : 0))
        await mounted.saveDraft()
        await mounted.autoSaveDraftOnDismiss()
        await mounted.send(bypassingSendGuard: true)
        #expect(await backend.writeCount == 0)
        #expect(await backend.bodyReadCount == 0)
        #expect(harness.storedRecovery == hint)
    }

    @Test("an inline image and a file survive an edit, Save and reopen on iOS", arguments: [false, true])
    func inlineImageAndFile(fileFirst: Bool) async throws {
        let backend = MockBackend(automaticDeliveryEnabled: false)
        let source = try await backend.sourceID(for: backend.currentMailbox())
        let id = UUID().uuidString
        let cid = "photo@brev.inline"
        let png = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        let text = Data("Separate file".utf8)
        let inline = try await backend.stageInlineAttachment(
            draftID: id, contentID: cid, filename: "photo.png", mimeType: "image/png", data: png, sourceID: source
        )
        let file = try await backend.uploadAttachment(
            draftID: id, data: text, filename: "note.txt", mimeType: "text/plain", sourceID: source
        )
        let original = try await backend.save(draft: Draft(
            id: id,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Photo and file",
            htmlBody: "<strong>Photo</strong> <img src=\"cid:\(cid)\">",
            attachmentIDs: fileFirst ? [file, inline] : [inline, file]
        ), sourceID: source)

        let staged = try await backend.localDraftAttachments(for: original, sourceID: source)
        let first = try Harness(backend: backend, original: original, sourceID: source, attachments: staged)
        defer { first.dispose() }
        try await first.prepare()
        await first.render { first.editor != nil }
        let editor = try #require(first.editor)
        editor.selectedRange = NSRange(location: 5, length: 0)
        editor.insertText("s")
        first.layout()
        await first.mounted?.saveDraft()
        first.dispose()

        let saved = try #require(await backend.draft(for: original.remoteID ?? original.id, sourceID: source))
        #expect(saved.htmlBody.contains("<strong>Photo"))
        #expect(saved.htmlBody != original.htmlBody)
        #expect(saved.htmlBody.contains("src=\"cid:\(cid)\""))
        let payloads = try await backend.localDraftAttachments(for: saved, sourceID: source)
        #expect(Set(payloads.map(\.data)) == [png, text])

        let second = try Harness(backend: backend, original: saved, sourceID: source, attachments: payloads)
        defer { second.dispose() }
        try await second.prepare()
        await second.render { second.editor != nil }
        let reopened = try #require(second.editor)
        #expect(ComposeRichTextHTMLSerializer.html(from: reopened.attributedText).contains("src=\"cid:\(cid)\""))
        await second.mounted?.saveDraft()
        #expect(try await backend.draft(for: saved.remoteID ?? saved.id, sourceID: source) == saved)
    }

    @Test("a reopened reply keeps its locked quote and its picture through signature changes and typing on iOS")
    func quoteAndPictureSurviveSignatureChanges() async throws {
        let backend = MockBackend(automaticDeliveryEnabled: false)
        let source = try await backend.sourceID(for: backend.currentMailbox())
        let id = UUID().uuidString
        let picture = "<img src=\"cid:photo@brev.inline\">"
        let quote = "<br><br>On Mon, Bob wrote:<br><blockquote>Can you come?</blockquote>"
        let png = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        let inline = try await backend.stageInlineAttachment(
            draftID: id, contentID: "photo@brev.inline", filename: "photo.png", mimeType: "image/png", data: png,
            sourceID: source
        )
        let original = try await backend.save(draft: Draft(
            id: id,
            threadID: "thread",
            inReplyToMessageID: "<parent@example.invalid>",
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Re: Hello",
            htmlBody: "<strong>Thanks</strong> \(picture)\(quote)",
            attachmentIDs: [inline],
            quoteBoundary: DraftQuoteBoundary(marker: "On Mon, Bob wrote:", edge: .bottom)
        ), sourceID: source)
        let staged = try await backend.localDraftAttachments(for: original, sourceID: source)
        let harness = try Harness(backend: backend, original: original, sourceID: source, attachments: staged)
        defer { harness.dispose() }
        try await harness.prepare()
        await harness.render { harness.editor != nil }
        let editor = try #require(harness.editor)
        let mounted = try #require(harness.mounted)
        let openingText = "Thanks \u{FFFC}\n\nOn Mon, Bob wrote:\n> Can you come?"
        #expect(editor.text == openingText)

        for signature in ["Ada", "Ada Example"] {
            mounted.applySignatureSelection(ComposeSignatureOption(id: signature, title: signature, body: signature))
            await harness.render { editor.text.contains("-- \n\(signature)\n\nOn Mon, Bob wrote:") }
            #expect(editor.text == "Thanks \u{FFFC}\n\n-- \n\(signature)\n\nOn Mon, Bob wrote:\n> Can you come?")
            try Self.expectLockedQuote(in: editor)
            await mounted.saveDraft()
            await harness.render { editor.isEditable }
            let saved = try #require(await backend.draft(for: original.remoteID ?? original.id, sourceID: source))
            #expect(saved.htmlBody == "<strong>Thanks</strong> \(picture)<br><br>-- <br>\(signature)\(quote)")
            #expect(saved.quoteBoundary == original.quoteBoundary)
            #expect(try await backend.localDraftAttachments(for: saved, sourceID: source).map(\.data) == [png])
        }

        mounted.applySignatureSelection(nil)
        await harness.render { editor.text == openingText }
        #expect(editor.text == openingText)
        try Self.expectLockedQuote(in: editor)
        await mounted.saveDraft()
        await harness.render { editor.isEditable }
        let cleared = try #require(await backend.draft(for: original.remoteID ?? original.id, sourceID: source))
        #expect(cleared.htmlBody == original.htmlBody)
        #expect(cleared.quoteBoundary == original.quoteBoundary)

        // The reply itself still takes text, also right after the picture.
        #expect(Self.typeText(" See you", at: NSRange(location: 8, length: 0), in: editor))
        await harness.render { mounted.flushedDismissalState().isDirty }
        await mounted.saveDraft()
        let edited = try #require(await backend.draft(for: original.remoteID ?? original.id, sourceID: source))
        #expect(edited.htmlBody == "<strong>Thanks</strong> \(picture) See you\(quote)")
        #expect(edited.threadID == original.threadID)
        #expect(edited.inReplyToMessageID == original.inReplyToMessageID)
        #expect(edited.quoteBoundary == original.quoteBoundary)
        #expect(try await backend.localDraftAttachments(for: edited, sourceID: source).map(\.data) == [png])
    }

    @Test("a file picked on iOS is attached, saved and still there when the draft is reopened")
    func pickedFileIsSaved() async throws {
        let backend = MockBackend(automaticDeliveryEnabled: false)
        let source = try await backend.sourceID(for: backend.currentMailbox())
        let original = try await backend.save(draft: Draft(
            id: UUID().uuidString,
            to: [Correspondent(email: "recipient@example.invalid")],
            subject: "Picked file",
            htmlBody: "<strong>See the file</strong>"
        ), sourceID: source)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("notes.txt")
        let contents = Data("Synthetic notes".utf8)
        try contents.write(to: file)

        let first = try Harness(backend: backend, original: original, sourceID: source)
        defer { first.dispose() }
        try await first.prepare()
        let mounted = try #require(first.mounted)
        #expect(!mounted.flushedDismissalState().isDirty)
        mounted.handleFilePick(.success([file]))
        await first.render { mounted.flushedDismissalState().isDirty }
        #expect(mounted.currentErrorMessage == nil)
        await mounted.saveDraft()
        first.dispose()
        // The draft keeps its own copy, so the picked file can go away.
        try FileManager.default.removeItem(at: file)

        let saved = try #require(await backend.draft(for: original.remoteID ?? original.id, sourceID: source))
        #expect(saved.htmlBody == original.htmlBody)
        let payloads = try await backend.localDraftAttachments(for: saved, sourceID: source)
        #expect(payloads.map(\.filename) == ["notes.txt"])
        #expect(payloads.map(\.mimeType) == ["text/plain"])
        #expect(payloads.map(\.data) == [contents])

        let second = try Harness(backend: backend, original: saved, sourceID: source, attachments: payloads)
        defer { second.dispose() }
        try await second.prepare()
        await second.mounted?.saveDraft()
        #expect(try await backend.draft(for: saved.remoteID ?? saved.id, sourceID: source) == saved)
        #expect(try await backend.localDraftAttachments(for: saved, sourceID: source).map(\.data) == [contents])
    }

    /// Tries to write, delete and format inside the quote. The text and its formatting must stay as they were.
    private static func expectLockedQuote(in editor: ComposeBodyTextView) throws {
        let before = NSAttributedString(attributedString: editor.attributedText)
        let quoted = (editor.text as NSString).range(of: "Can you come?")
        #expect(!typeText("X", at: NSRange(location: quoted.location + 3, length: 0), in: editor))
        #expect(!typeText("", at: quoted, in: editor))
        editor.selectedRange = quoted
        try #require(editor.delegate as? ComposeIOSRichTextTarget).toggleBold()
        #expect(editor.text == before.string)
        let html = ComposeRichTextHTMLSerializer.html(from: before)
        #expect(ComposeRichTextHTMLSerializer.html(from: editor.attributedText) == html)
    }

    /// Types like the keyboard does: UIKit asks the editor before it changes the text.
    private static func typeText(_ text: String, at range: NSRange, in editor: ComposeBodyTextView) -> Bool {
        editor.selectedRange = range
        guard editor.delegate?.textView?(editor, shouldChangeTextIn: range, replacementText: text) != false else { return false }
        if text.isEmpty { editor.deleteBackward() } else { editor.insertText(text) }
        return true
    }

    private static func emphasizedFont(
        _ traits: UIFontDescriptor.SymbolicTraits,
        base: UIFont
    ) -> UIFont {
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(traits) else { return base }
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }

    @MainActor
    private final class Harness {
        var mounted: ComposeView?
        private var window: UIWindow?
        private var host: UIHostingController<AnyView>?
        var closeCount = 0
        var completions: [ComposeCompletion] = []
        private(set) var backgroundTasks = (begun: 0, ended: 0)
        private var makeRoot: (ScenePhase) -> AnyView = { _ in AnyView(EmptyView()) }
        private let defaultsName: String
        private let defaults: UserDefaults
        private let accountID: String
        private let sourceID: MailSourceID?

        var storedRecovery: ComposeDraftRecoverySnapshot? {
            ComposeDraftRecoveryStore.load(accountID: accountID, sourceID: sourceID, defaults: defaults)
        }

        init(
            backend: any MailBackend,
            original: Draft,
            recovery: Bool = false,
            format: String = "richText",
            sourceID: MailSourceID? = nil,
            attachments: [MIMEMessageAttachment] = [],
            isServerSourced: Bool = false,
            sharedDefaults: UserDefaults? = nil
        ) throws {
            defaultsName = "ComposeDraftPreservationIOSTests.\(UUID().uuidString)"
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
               let snapshot = ComposeDraftRecoverySnapshot.recoverableNewMessageDraft(from: original) {
                ComposeDraftRecoveryStore.save(snapshot, accountID: accountID, sourceID: sourceID, defaults: defaults)
            }
            var view = ComposeView(
                backend: backend,
                sourceID: sourceID,
                from: Correspondent(email: "sender@example.invalid"),
                senderOptions: [],
                recoveredDraft: recovery ? storedRecovery : nil,
                existingDraft: recovery ? nil : original,
                existingDraftAttachments: attachments,
                existingDraftIsServerSourced: isServerSourced,
                recoveryDefaults: defaults,
                onClose: { [weak self] in self?.closeCount += 1 },
                onCompletion: { [weak self] completion, _ in
                    guard let self else { return }
                    completions.append(completion)
                    updateComposeDraftRecovery(for: completion, accountID: accountID, sourceID: sourceID, defaults: defaults)
                }
            )
            view.inspection = { [weak self] in self?.mounted = $0 }
            let size = CGSize(width: 390, height: 740)
            let root = view.brevPreferenceStore(defaults)
            makeRoot = { AnyView(root.environment(\.scenePhase, $0)) }
            let controller = UIHostingController(rootView: makeRoot(.active))
            let uiWindow = UIWindow(frame: CGRect(origin: .zero, size: size))
            uiWindow.rootViewController = controller
            uiWindow.makeKeyAndVisible()
            controller.view.frame = CGRect(origin: .zero, size: size)
            controller.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host = controller
            window = uiWindow
        }

        func layout() {
            host?.view.setNeedsLayout()
            host?.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        /// Sends the compose to the background, waits for what it saves there
        /// and returns to the foreground.
        func visitBackground() async {
            let beginTask = ComposeBackgroundTime.beginTask
            defer { ComposeBackgroundTime.beginTask = beginTask }
            ComposeBackgroundTime.beginTask = { [weak self] _ in
                self?.backgroundTasks.begun += 1
                return { self?.backgroundTasks.ended += 1 }
            }
            host?.rootView = makeRoot(.background)
            layout()
            _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: .seconds(30))
            await render { backgroundTasks.begun == backgroundTasks.ended }
            host?.rootView = makeRoot(.active)
            layout()
        }

        func prepare() async throws {
            let mounted = try #require(mounted)
            await mounted.restoreDraftIfNeeded()
            layout()
        }

        func render(until condition: () -> Bool) async {
            for _ in 0 ..< 500 {
                layout()
                if condition() { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }

        var editor: ComposeBodyTextView? {
            guard let rootView = host?.view else { return nil }
            return Self.editor(in: rootView)
        }

        private static func editor(in view: UIView) -> ComposeBodyTextView? {
            if let editor = view as? ComposeBodyTextView { return editor }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }

        func removeComposer() {
            host?.rootView = AnyView(EmptyView())
            layout()
        }

        func dispose(removeDefaults: Bool = true) {
            removeComposer()
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
            host = nil
            mounted = nil
            if removeDefaults {
                defaults.removePersistentDomain(forName: defaultsName)
            }
        }
    }
}
#endif
