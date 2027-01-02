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

import BrevAI
import BrevDesign
import SwiftUI

/// What has to happen before Ask Brev can take a question.
enum MailboxChatDisabledReason: Equatable, Sendable {
    case missingBackend
    case notEnabled
    case consentRequired

    /// The one step that changes it.
    enum Step: Equatable, Sendable {
        case chooseService
        case turnOn
    }

    var step: Step {
        self == .missingBackend ? .chooseService : .turnOn
    }

    var message: String {
        switch step {
        case .chooseService:
            #if os(macOS)
            String(
                localized: "Choose an AI service for this account first. It can run on this Mac or online.",
                bundle: .module
            )
            #else
            String(
                localized: "Choose an AI service for this account first. It can run on this device or online.",
                bundle: .module
            )
            #endif
        case .turnOn:
            String(localized: "AI is turned off.", bundle: .module)
        }
    }

    var actionTitle: String {
        switch step {
        case .chooseService: String(localized: "Set Up AI…", bundle: .module)
        case .turnOn: String(localized: "Turn On AI…", bundle: .module)
        }
    }
}

/// Whether AI may be used here, and with which service.
struct MailboxChatAvailabilityState: Equatable, Sendable {
    let settings: AIWriterSettings
    let hasProviderBackend: Bool
}

enum MailboxChatAvailability {
    static func disabledReason(
        in state: MailboxChatAvailabilityState
    ) -> MailboxChatDisabledReason? {
        if !state.hasProviderBackend { return .missingBackend }
        if !state.settings.isEnabled { return .notEnabled }
        if !state.settings.consentGiven { return .consentRequired }
        return nil
    }
}

extension View {
    /// Asks once before mail text goes to an AI service. The question names the
    /// service that gets it, and nothing is sent when it is answered.
    /// - Parameters:
    ///   - isPresented: Whether the question is on screen.
    ///   - backend: The service that would be used.
    ///   - onAllow: Runs after AI was turned on, for a press that led here.
    func aiConsentPrompt(
        isPresented: Binding<Bool>,
        backend: (any AIBackend)?,
        onAllow: @escaping () -> Void = {}
    ) -> some View {
        modifier(AIConsentPrompt(isPresented: isPresented, backend: backend, onAllow: onAllow))
    }
}

private struct AIConsentPrompt: ViewModifier {
    @BrevPreference(AIWriterSettings.Key.isEnabled) private var isEnabled = false
    @BrevPreference(AIWriterSettings.Key.consentGiven) private var consentGiven = false

    @Binding var isPresented: Bool
    let backend: (any AIBackend)?
    let onAllow: () -> Void

    func body(content: Content) -> some View {
        content.alert(
            String(localized: "turnOnAI.question", defaultValue: "Turn on AI?", bundle: .module),
            isPresented: $isPresented
        ) {
            Button(String(localized: "turnOn.action", defaultValue: "Turn On", bundle: .module)) {
                consentGiven = true
                isEnabled = true
                onAllow()
            }
            Button(String(localized: "Not Now", bundle: .module), role: .cancel) {}
        } message: {
            Text(verbatim: AIWriterDisclosure.consentMessage(for: backend))
        }
    }
}

/// Ask Brev before it can take a question: what it does, what is missing and
/// the one button that fixes it.
struct AssistantSetupState: View {
    let reason: MailboxChatDisabledReason
    /// `nil` where the host has no Settings to open. The text still says what is missing.
    let onOpenSettings: (() -> Void)?
    let onTurnOn: () -> Void

    var body: some View {
        BrevEmptyState(
            title: String(localized: "Ask about your mail", bundle: .module),
            message: [
                String(localized: "Get answers with links to the messages they come from.", bundle: .module),
                reason.message,
            ].joined(separator: " "),
            systemImage: "sparkles",
            actionTitle: action == nil ? nil : reason.actionTitle,
            onAction: action
        )
    }

    private var action: (() -> Void)? {
        switch reason.step {
        case .chooseService: onOpenSettings
        case .turnOn: onTurnOn
        }
    }
}

/// AI was turned off, or lost its service, in the middle of a conversation. It
/// takes the place of the field, so nobody writes a question that can't be sent.
struct AssistantBlockedNotice: View {
    let reason: MailboxChatDisabledReason
    let onOpenSettings: (() -> Void)?
    let onTurnOn: () -> Void

    var body: some View {
        let action: (() -> Void)? = switch reason.step {
        case .chooseService: onOpenSettings
        case .turnOn: onTurnOn
        }
        BrevInlineStatus(
            message: reason.message,
            actionTitle: action == nil ? nil : reason.actionTitle,
            onAction: action,
            lineLimit: nil
        )
        .brevInlineStatusPlacement(.form)
    }
}
