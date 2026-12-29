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
import BrevThemes
import SwiftUI
import Testing
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

@Suite("ReaderQuickReplyBar")
struct ReaderQuickReplyBarTests {
    @Test("folding preserves the draft for the same message and isolates other sending accounts")
    @MainActor
    func draftContinuity() {
        let draft = ReaderReplyDraft()
        func binding(_ message: String, _ mailbox: String, recipient: String = "friend@example.org") -> Binding<String> {
            let header = MessageHeader(
                id: message, threadID: "thread", folderID: "inbox", from: Correspondent(email: recipient),
                subject: "Subject", snippet: "", date: .distantPast
            )
            let source = MailSourceID(accountID: "demo", mailboxID: mailbox)
            return draft.binding(to: MailRootReplyTarget(
                header: header, routing: .init(sendingSourceID: source, quotedMessageSourceID: nil),
                senderEmail: "me@example.org", recipients: [recipient]
            ), isConversation: false)
        }
        let outer = binding("1", "a")
        outer.wrappedValue = "Unsent"
        #expect(binding("1", "a").wrappedValue == "Unsent")
        #expect(binding("2", "a").wrappedValue.isEmpty)
        #expect(binding("1", "a", recipient: "other@example.org").wrappedValue.isEmpty)
        let other = binding("1", "b")
        #expect(other.wrappedValue.isEmpty)
        other.wrappedValue = "Other"
        outer.wrappedValue = ""
        #expect(other.wrappedValue == "Other")
    }

    @Test("send and auxiliary button targets match platform HIG sizes")
    func buttonTargetSizes() {
        #expect(ReaderQuickReplyLayoutPolicy.sendButtonSize(isTouchPlatform: false) == 36)
        #expect(ReaderQuickReplyLayoutPolicy.sendButtonSize(isTouchPlatform: true) == 44)
        #expect(ReaderQuickReplyLayoutPolicy.auxiliaryButtonSize(isTouchPlatform: false) == 28)
        #expect(ReaderQuickReplyLayoutPolicy.auxiliaryButtonSize(isTouchPlatform: true) == 44)
        #expect(ReaderQuickReplyLayoutPolicy.undoButtonSize(isTouchPlatform: false) == 32)
        #expect(ReaderQuickReplyLayoutPolicy.undoButtonSize(isTouchPlatform: true) == 44)
        #expect(ReaderQuickReplyLayoutPolicy.inputCornerRadius(isTouchPlatform: true) == 20)
    }

    @Test("canSend requires non-whitespace draft text and an enabled idle bar")
    func canSendPolicy() {
        #expect(!ReaderQuickReplyLayoutPolicy.canSend(draftText: "", isDisabled: false, isSending: false))
        #expect(!ReaderQuickReplyLayoutPolicy.canSend(draftText: "   \n\t ", isDisabled: false, isSending: false))
        #expect(!ReaderQuickReplyLayoutPolicy.canSend(draftText: "Sounds good", isDisabled: true, isSending: false))
        #expect(!ReaderQuickReplyLayoutPolicy.canSend(draftText: "Sounds good", isDisabled: false, isSending: true))
        #expect(ReaderQuickReplyLayoutPolicy.canSend(draftText: "Sounds good", isDisabled: false, isSending: false))
    }

    @Test("quick reply bar and bottom fade lay out cleanly in light and dark themes", arguments: [false, true])
    @MainActor
    func barAndBottomFadeLayout(dark: Bool) {
        let theme = dark ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = ReaderQuickReplyBar(
            recipientName: "Ada Nyström",
            onSend: { _ in true },
            onExpand: { _ in },
            isDisabled: false
        )
        .background {
            ReaderQuickReplyBottomFade()
        }
        .brevTheme(theme)
        .environment(\.colorScheme, dark ? .dark : .light)

        #if os(macOS)
        let host = NSHostingController(rootView: view)
        host.view.frame = NSRect(x: 0, y: 0, width: 480, height: 80)
        host.view.layoutSubtreeIfNeeded()
        #expect(host.view.fittingSize.height >= 48)
        #elseif canImport(UIKit)
        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 80)
        host.view.layoutIfNeeded()
        #expect(host.sizeThatFits(in: CGSize(width: 390, height: 80)).height >= 56)
        #endif
    }

    #if os(macOS)
    @Test("the displayed From address opens the composer without losing the reply")
    @MainActor
    func senderButtonExpandsReply() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 160), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var expanded: String?
        let view = ReaderQuickReplyBar(
            recipientName: "Ada", fromAddress: "team@example.org", accountCategory: .red,
            onSend: { _ in false }, onExpand: { expanded = $0 }, isDisabled: false,
            draft: .constant("Yes, Tuesday.")
        )
        window.contentView = NSHostingView(rootView: view.brevTheme(.brevMonoLight))
        let button = try await MailHostedControl.element(in: window, containing: "team@example.org", role: .button)
        try #require(button.press())
        #expect(expanded == "Yes, Tuesday.")
    }

    @Test("VoiceOver says who the reply field answers")
    @MainActor
    func fieldName() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 160), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = ReaderQuickReplyBar(recipientName: "Ada", onSend: { _ in false }, onExpand: { _ in }, isDisabled: false)
        window.contentView = NSHostingView(rootView: view.brevTheme(.brevMonoLight))
        _ = try await MailHostedControl.element(in: window, containing: "Reply to Ada", role: .textField)
    }

    @Test("a failed quick reply shows what went wrong, not only that it failed")
    @MainActor
    func failureExplanation() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 160), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: FailingReplyOwner().brevTheme(.brevMonoLight))

        let send = try await MailHostedControl.element(in: window, containing: "Send reply", role: .button)
        try #require(send.press())
        // The undo countdown runs first. On a busy machine each of its seconds can take several.
        _ = try await MailHostedControl.element(in: window, containing: FailingReplyOwner.explanation, within: .seconds(60))
    }
    #endif
}

#if os(macOS)
/// Keeps the explanation as the mail root does: it passes the binding on and never reads it.
private struct FailingReplyOwner: View {
    static let explanation = "The mailbox is over its quota."

    @State private var failureMessage: String?
    @State private var draft = "On my way"

    var body: some View {
        ReaderQuickReplyBar(
            recipientName: "Ada",
            onSend: { _ in
                failureMessage = Self.explanation
                return false
            },
            onExpand: { _ in },
            isDisabled: false,
            failureMessage: $failureMessage,
            draft: $draft
        )
    }
}
#endif
