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

@testable import BrevMail
import Foundation
import Testing

@Suite("Compose send start order")
@MainActor
struct ComposeSendStartTests {
    private static let external = ComposeSendGuardSnapshot(
        fromEmail: "me@example.com",
        to: ["friend@other.example"],
        cc: [],
        bcc: [],
        subject: "Hello",
        bodyText: "Hi there",
        hasAttachments: false
    )

    private static let internalOnly = ComposeSendGuardSnapshot(
        fromEmail: "me@example.com",
        to: ["colleague@example.com"],
        cc: [],
        bcc: [],
        subject: "Hello",
        bodyText: "Hi there",
        hasAttachments: false
    )

    private static let warningsOn = ComposeSendGuardPreferences(
        attachmentReminderEnabled: true,
        externalRecipientWarningEnabled: true
    )

    /// Records what one Send press did.
    private final class Recorder {
        var warnings: [ComposeSendGuardWarning] = []
        var pendingCountdown: (@MainActor () async -> Void)?
        var sends: [Bool] = []
    }

    private func start(
        bypassingSendGuard: Bool,
        snapshot: @escaping @MainActor () -> ComposeSendGuardSnapshot,
        recorder: Recorder
    ) {
        ComposeSendStart.start(
            bypassingSendGuard: bypassingSendGuard,
            snapshot: snapshot,
            preferences: Self.warningsOn,
            warn: { recorder.warnings.append($0) },
            beginCountdown: { recorder.pendingCountdown = $0 },
            send: { recorder.sends.append($0) }
        )
    }

    @Test("a send warning appears before the Undo Send countdown starts")
    func warningComesBeforeCountdown() {
        let recorder = Recorder()
        start(bypassingSendGuard: false, snapshot: { Self.external }, recorder: recorder)

        #expect(recorder.warnings == [.externalRecipients])
        #expect(recorder.pendingCountdown == nil)
        #expect(recorder.sends.isEmpty)
    }

    @Test("Send Anyway starts the countdown, and the send after it skips the warning")
    func confirmedWarningStartsCountdown() async throws {
        let recorder = Recorder()
        start(bypassingSendGuard: true, snapshot: { Self.external }, recorder: recorder)

        #expect(recorder.warnings.isEmpty)
        #expect(recorder.sends.isEmpty)
        let countdown = try #require(recorder.pendingCountdown)
        await countdown()
        #expect(recorder.sends == [true])
    }

    @Test("both risks are acknowledged together before a single undo countdown")
    func combinedWarningBeforeCountdown() async throws {
        let recorder = Recorder()
        var draft = Self.external
        draft.bodyText = "Se vedlegget."
        start(bypassingSendGuard: false, snapshot: { draft }, recorder: recorder)
        #expect(recorder.warnings == [.missingAttachmentAndExternalRecipients])
        #expect(recorder.pendingCountdown == nil)
        start(bypassingSendGuard: true, snapshot: { draft }, recorder: recorder)
        #expect(recorder.sends.isEmpty)
        let countdown = try #require(recorder.pendingCountdown)
        await countdown()
        #expect(recorder.sends == [true])
    }

    @Test("a draft without warnings starts the countdown and sends unchanged")
    func cleanDraftStartsCountdown() async throws {
        let recorder = Recorder()
        start(bypassingSendGuard: false, snapshot: { Self.internalOnly }, recorder: recorder)

        #expect(recorder.warnings.isEmpty)
        let countdown = try #require(recorder.pendingCountdown)
        await countdown()
        #expect(recorder.sends == [true])
    }

    @Test("a draft edited during the countdown is checked again when it sends")
    func editDuringCountdownRechecks() async throws {
        let recorder = Recorder()
        var current = Self.internalOnly
        start(bypassingSendGuard: false, snapshot: { current }, recorder: recorder)

        let countdown = try #require(recorder.pendingCountdown)
        current = Self.external
        await countdown()
        #expect(recorder.sends == [false])
    }
}
