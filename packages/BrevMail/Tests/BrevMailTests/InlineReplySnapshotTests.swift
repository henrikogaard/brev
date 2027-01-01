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
import BrevAI
import BrevBackend
import BrevDesign
@testable import BrevMail
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

/// The reply docked under the reader (#302 slice 1): the full composer with
/// its own action row instead of the window toolbar. Set
/// `RECORD_SNAPSHOTS=YES` to record.
@Suite("Inline reply snapshots")
@MainActor
struct InlineReplySnapshotTests {
    @Test("Quick Reply shows the sending address and account colour", arguments: [false, true])
    func quickReplySender(dark: Bool) {
        let theme = dark ? BrevTheme.brevMonoDark : .brevMonoLight
        let size = CGSize(width: 480, height: 104)
        let view = ReaderQuickReplyBar(
            recipientName: "Maya", fromAddress: "team@example.org", accountCategory: .red,
            onSend: { _ in true }, onExpand: { _ in }, isDisabled: false,
            draft: .constant("See you Tuesday.")
        )
        .frame(width: size.width, height: size.height)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        // Offscreen snapshots have no desktop to sample for native glass.
        .environment(\._accessibilityReduceTransparency, true)
        let host = NSHostingController(rootView: view)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        defer { window.contentViewController = nil; window.close() }
        host.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.view.frame = CGRect(origin: .zero, size: size)
        window.layoutIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        assertSnapshot(
            of: organizerImage(of: host, size: size), as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: dark ? "dark" : "light",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("docked reply across light and dark themes", arguments: [
        "brevMonoLight", "brevMonoDark", "solarizedLight", "solarizedDark", "gruvboxLight", "gruvboxDark",
    ])
    func dockedReply(_ themeName: String) throws {
        try assertDockedReply(themeName, testName: "dockedReply(_:)", aiWriterOn: false)
    }

    /// With AI Writer on, the quick reply starters and the "Describe your
    /// reply" field sit under the fields (#302 slice 2).
    @Test("docked reply with quick reply starters", arguments: [
        "brevMonoLight", "brevMonoDark", "solarizedLight", "solarizedDark", "gruvboxLight", "gruvboxDark",
    ])
    func dockedReplyWithStarters(_ themeName: String) throws {
        try assertDockedReply(themeName, testName: "dockedReplyWithStarters(_:)", aiWriterOn: true)
    }

    /// An open AI preview in the fixed-height dock: the fields, the starters
    /// and the message step aside so the draft text stays readable (#302).
    @Test("docked reply with an AI preview", arguments: [
        "brevMonoLight", "brevMonoDark", "solarizedLight", "solarizedDark", "gruvboxLight", "gruvboxDark",
    ])
    func dockedReplyWithAIPreview(_ themeName: String) throws {
        try assertDockedReply(
            themeName,
            testName: "dockedReplyWithAIPreview(_:)",
            aiWriterOn: true,
            suggestion: (.declinePolitely, .success(Self.suggestedText))
        )
    }

    /// What the person asked for stands above the suggestion, and a longer one scrolls.
    @Test("docked reply with a described reply", arguments: ["brevMonoLight", "brevMonoDark"])
    func dockedReplyWithDescribedReply(_ themeName: String) throws {
        try assertDockedReply(
            themeName,
            testName: "dockedReplyWithDescribedReply(_:)",
            aiWriterOn: true,
            suggestion: (
                .described("say yes, but ask for the notes from the last two reviews first"),
                .success(Self.suggestedText + "\nAlex\n\nP.S. The links in the last mail no longer work.")
            )
        )
    }

    @Test("docked reply while AI Writer works and after it failed", arguments: ["writing", "failed"])
    func dockedReplyWithoutSuggestion(_ state: String) throws {
        try assertDockedReply(
            "brevMonoLight",
            named: state,
            testName: "dockedReplyWithoutSuggestion(_:)",
            aiWriterOn: true,
            suggestion: (
                .askForMoreTime,
                state == "writing"
                    ? .loading
                    : .failure("Couldn't write a suggestion. The AI service can't be reached.")
            )
        )
    }

    /// In a narrow reader the starters gather in a menu and the preview's buttons take two rows.
    @Test("docked reply in a narrow reader", arguments: ["starters", "preview"])
    func dockedReplyInNarrowReader(_ state: String) throws {
        try assertDockedReply(
            "brevMonoLight",
            named: state,
            testName: "dockedReplyInNarrowReader(_:)",
            aiWriterOn: true,
            width: 440,
            suggestion: state == "starters" ? nil : (.declinePolitely, .success(Self.suggestedText))
        )
    }

    private static let suggestedText = """
    Hi Maya,

    Thanks for including me. I can't make the final review this time, \
    but I'm happy to read the notes afterwards.

    Best regards
    """

    private func assertDockedReply(
        _ themeName: String,
        named name: String? = nil,
        testName: String,
        aiWriterOn: Bool,
        width: CGFloat = 760,
        suggestion: (starter: InlineReplyStarter, phase: ComposeAIPreviewState.Phase)? = nil
    ) throws {
        // Match the quoted attribution in these fixtures regardless of the host region.
        let previousLocale = ComposeReplyFormatter.localeOverride
        let previousZone = ComposeReplyFormatter.timeZoneOverride
        ComposeReplyFormatter.localeOverride = Locale(identifier: "nb_NO")
        ComposeReplyFormatter.timeZoneOverride = TimeZone(identifier: "Europe/Oslo")
        defer {
            ComposeReplyFormatter.localeOverride = previousLocale
            ComposeReplyFormatter.timeZoneOverride = previousZone
        }
        let theme = try #require(Self.theme(named: themeName))
        let backend = MockBackend(supportsScheduledSend: false)
        let original = MessageHeader(
            id: "original", threadID: "t", folderID: "inbox",
            from: Correspondent(name: "Maya Okafor", email: "maya@example.com"),
            subject: "Q4 roadmap: final review", snippet: "", date: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let suiteName = "InlineReplySnapshotTests-\(testName)-\(name ?? themeName)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(aiWriterOn, forKey: AIWriterSettings.Key.isEnabled)
        defaults.set(aiWriterOn, forKey: AIWriterSettings.Key.consentGiven)
        let view = ComposeView(
            backend: backend,
            from: Correspondent(name: backend.account.displayName, email: backend.account.emailAddress),
            senderOptions: [],
            replyingTo: original,
            prefill: ComposePrefill(bodyText: Self.typedText),
            aiBackend: aiWriterOn ? StarterSnapshotAIBackend() : nil,
            recoveryDefaults: defaults,
            hostStyle: .inline,
            initialAIPreview: suggestion.map { Self.preview($0.starter, phase: $0.phase, replyingTo: original) }
        )
        .frame(width: width, height: MailRootInlineReplyLayout.height)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .tint(theme.accent.color)
        .brevPreferenceStore(defaults)
        .htmlBodyRenderTarget(.staticSnapshot)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))
        // The CI Mac has Reduce Transparency on, which draws a plain fallback instead of the usual look.
        .environment(\._accessibilityReduceTransparency, false)
        let size = CGSize(width: width, height: MailRootInlineReplyLayout.height)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: theme.mode.colorScheme == .dark ? .darkAqua : .aqua)
        host.view.frame = CGRect(origin: .zero, size: size)
        assertSnapshot(of: host, as: .image(precision: 0.99, perceptualPrecision: 0.98, size: size), named: name ?? themeName,
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil,
                       testName: testName)
    }

    private static let typedText = "Sounds good, see you Tuesday."

    /// A preview for the message as the dock opens it, so its buttons can be pressed.
    private static func preview(
        _ starter: InlineReplyStarter,
        phase: ComposeAIPreviewState.Phase,
        replyingTo original: MessageHeader
    ) -> ComposeAIPreviewState {
        let placement = ComposeReplyQuotePlacement.load()
        let body = ComposeReplyPrefillPolicy.bodyText(
            prefillBodyText: typedText,
            replyBody: ComposeReplyFormatter.body(for: original, placement: placement),
            placement: placement
        )
        return ComposeAIPreviewState(
            id: 1,
            action: .replyStarter(starter),
            request: ComposeAIShortcutRequest(
                action: .improveWriting,
                bodyText: body,
                target: .wholeDraft,
                written: ComposeWrittenText(
                    body: body,
                    quoteProtection: ComposeQuoteProtection(
                        marker: ComposeReplyFormatter.quoteMarker(for: original), edge: .bottom
                    ),
                    managedSignatureBody: nil
                )
            ),
            providerLabel: "Sent to: Snapshot AI",
            phase: phase
        )
    }

    private static func theme(named name: String) -> BrevTheme? {
        switch name {
        case "brevMonoLight": .brevMonoLight
        case "brevMonoDark": .brevMonoDark
        case "solarizedLight": .solarizedLight
        case "solarizedDark": .solarizedDark
        case "gruvboxLight": .gruvboxLight
        case "gruvboxDark": .gruvboxDark
        default: nil
        }
    }
}

private struct StarterSnapshotAIBackend: AIBackend {
    let identifier = "snapshot-ai"
    let displayName = "Snapshot AI"
    let transparencyLabel = "Sent to: Snapshot AI"

    func generateReply(to messages: [AIMessage], instruction: String?) async throws -> AIResponse {
        AIResponse(text: "Unused")
    }

    func shortcut(_ action: AIShortcutAction, on text: String) async throws -> AIResponse {
        AIResponse(text: "Unused")
    }
}
#endif
