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

import Foundation

/// Shared opt-in state for AI Writer.
///
/// Both compose and settings use this model and its storage keys so
/// enabling, disabling, and resetting consent cannot drift between
/// surfaces.
public struct AIWriterSettings: Equatable, Sendable {
    public enum Key {
        public static let isEnabled = "ai.enabled"
        public static let consentGiven = "ai.consentGiven"
        public static let proactiveOnDeviceTriageEnabled = "ai.proactiveOnDeviceTriageEnabled"
        public static let composeVoiceMatchingEnabled = "ai.composeVoiceMatchingEnabled.v1"
        public static let threadSummaryCalendarContextEnabled = "ai.threadSummaryCalendarContextEnabled.v1"
        public static let isDraftingEnabled = "ai.draftingEnabled.v1"
    }

    public var isEnabled: Bool
    public var consentGiven: Bool
    /// Opt-in flag allowing automatic local thread summaries and priority triage
    /// strictly when the active backend is zero-network on-device. Always defaults to `false`.
    public var proactiveOnDeviceTriageEnabled: Bool
    /// Opt-in flag allowing Compose AI prompts to include local style preferences and up to 3 redacted
    /// recipient/domain-matched Sent snippets. Always defaults to `false`.
    public var composeVoiceMatchingEnabled: Bool
    /// Opt-in flag allowing manual thread summaries to include thread-relevant cached upcoming meetings
    /// and anonymized overlap notes. Always defaults to `false`.
    public var threadSummaryCalendarContextEnabled: Bool
    /// Whether the compose window offers to write and improve drafts. On until the user turns it off.
    public var isDraftingEnabled: Bool

    public var isAvailable: Bool {
        isEnabled && consentGiven
    }

    /// Whether the user has opted into both AI and proactive zero-network on-device triage.
    public var isProactiveOnDeviceTriageAvailable: Bool {
        isAvailable && proactiveOnDeviceTriageEnabled
    }

    /// Whether Compose AI may enrich prompts with local style preferences and recipient/domain-matched Sent snippets.
    public var isComposeVoiceMatchingAvailable: Bool {
        isAvailable && composeVoiceMatchingEnabled
    }

    /// Whether manual thread summaries may include thread-relevant cached calendar context and anonymized conflicts.
    public var isThreadSummaryCalendarContextAvailable: Bool {
        isAvailable && threadSummaryCalendarContextEnabled
    }

    public static let defaults = AIWriterSettings(
        isEnabled: false,
        consentGiven: false,
        proactiveOnDeviceTriageEnabled: false,
        composeVoiceMatchingEnabled: false,
        threadSummaryCalendarContextEnabled: false
    )

    public init(
        isEnabled: Bool,
        consentGiven: Bool,
        proactiveOnDeviceTriageEnabled: Bool = false,
        composeVoiceMatchingEnabled: Bool = false,
        threadSummaryCalendarContextEnabled: Bool = false,
        isDraftingEnabled: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.consentGiven = consentGiven
        self.proactiveOnDeviceTriageEnabled = proactiveOnDeviceTriageEnabled
        self.composeVoiceMatchingEnabled = composeVoiceMatchingEnabled
        self.threadSummaryCalendarContextEnabled = threadSummaryCalendarContextEnabled
        self.isDraftingEnabled = isDraftingEnabled
    }

    public static func load(from defaults: UserDefaults = .standard) -> AIWriterSettings {
        AIWriterSettings(
            isEnabled: bool(
                for: Key.isEnabled,
                defaultValue: Self.defaults.isEnabled,
                defaults: defaults
            ),
            consentGiven: bool(
                for: Key.consentGiven,
                defaultValue: Self.defaults.consentGiven,
                defaults: defaults
            ),
            proactiveOnDeviceTriageEnabled: bool(
                for: Key.proactiveOnDeviceTriageEnabled,
                defaultValue: Self.defaults.proactiveOnDeviceTriageEnabled,
                defaults: defaults
            ),
            composeVoiceMatchingEnabled: bool(
                for: Key.composeVoiceMatchingEnabled,
                defaultValue: Self.defaults.composeVoiceMatchingEnabled,
                defaults: defaults
            ),
            threadSummaryCalendarContextEnabled: bool(
                for: Key.threadSummaryCalendarContextEnabled,
                defaultValue: Self.defaults.threadSummaryCalendarContextEnabled,
                defaults: defaults
            ),
            isDraftingEnabled: bool(
                for: Key.isDraftingEnabled,
                defaultValue: Self.defaults.isDraftingEnabled,
                defaults: defaults
            )
        )
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(isEnabled, forKey: Key.isEnabled)
        defaults.set(consentGiven, forKey: Key.consentGiven)
        defaults.set(proactiveOnDeviceTriageEnabled, forKey: Key.proactiveOnDeviceTriageEnabled)
        defaults.set(composeVoiceMatchingEnabled, forKey: Key.composeVoiceMatchingEnabled)
        defaults.set(threadSummaryCalendarContextEnabled, forKey: Key.threadSummaryCalendarContextEnabled)
        defaults.set(isDraftingEnabled, forKey: Key.isDraftingEnabled)
    }

    public mutating func setAvailable(_ isAvailable: Bool) {
        isEnabled = isAvailable
        if isAvailable {
            consentGiven = true
        }
    }

    private static func bool(
        for key: String,
        defaultValue: Bool,
        defaults: UserDefaults
    ) -> Bool {
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.bool(forKey: key)
    }
}

/// What Brev tells people about where the text for AI goes.
public struct AIWriterDisclosure: Equatable, Sendable {
    /// Name of the service, for lists of services.
    public let displayName: String
    /// Where the text goes, shown beside every AI action.
    public let transparencyLabel: String

    /// AI that an account's own mail provider runs.
    public static let defaultProvider = AIWriterDisclosure(
        displayName: String(localized: "Your mail provider's AI", bundle: .module),
        transparencyLabel: String(localized: "Sent to: your mail provider", bundle: .module)
    )

    /// Shown in place of AI actions for an account without an AI service.
    public static var noServiceMessage: String {
        String(localized: "Choose an AI service for this account in Settings → AI.", bundle: .module)
    }

    /// Chat context disclosed both when choosing an assistant and when turning AI back on.
    public static var chatContext: String {
        String(
            localized: "The assistant can search downloaded mail and use your selection and chat history. Chat can also include calendar events and tasks from other accounts, and saved facts if memory is on.",
            bundle: .module
        )
    }

    /// Where a request goes and how to turn AI off again.
    /// - Parameter backend: The service the account uses. Its own label is
    ///   part of the message, so the question names the real destination.
    public static func consentMessage(for backend: (any AIBackend)?) -> String {
        let turnOff = String(
            localized: "You can turn AI off at any time in Settings → AI.",
            bundle: .module
        )
        if let backend, backend.isOnDeviceZeroNetwork {
            return [
                String(
                    localized: "This assistant processes your requests and mail on this device.",
                    bundle: .module
                ),
                chatContext,
                turnOff
            ].joined(separator: " ")
        }
        let message = [
            String(
                localized: "When you ask for help, Brev sends your request and relevant mail or drafts to your AI service.",
                bundle: .module
            ),
            chatContext,
            turnOff
        ].joined(separator: " ")
        return [message, backend?.transparencyLabel].compactMap { $0 }.joined(separator: "\n\n")
    }
}
