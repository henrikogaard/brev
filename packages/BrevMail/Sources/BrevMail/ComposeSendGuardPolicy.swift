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

struct ComposeSendGuardPreferences: Equatable, Sendable {
    static let attachmentReminderKey = "compose.attachmentReminderEnabled"
    static let externalRecipientWarningKey = "compose.externalRecipientWarningEnabled"

    var attachmentReminderEnabled: Bool
    var externalRecipientWarningEnabled: Bool

    static func load(from defaults: UserDefaults = .standard) -> Self {
        Self(
            attachmentReminderEnabled: bool(
                for: attachmentReminderKey,
                defaultValue: true,
                defaults: defaults
            ),
            externalRecipientWarningEnabled: bool(
                for: externalRecipientWarningKey,
                defaultValue: false,
                defaults: defaults
            )
        )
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

struct ComposeSendGuardSnapshot: Equatable, Sendable {
    var fromEmail: String
    var to: [String]
    var cc: [String]
    var bcc: [String]
    var subject: String
    var bodyText: String
    var hasAttachments: Bool
}

enum ComposeSendGuardWarning: String, Identifiable, Equatable, Sendable {
    case missingAttachment
    case externalRecipients
    case missingAttachmentAndExternalRecipients

    var id: String { rawValue }

    var title: String {
        switch self {
        case .missingAttachment:
            return String(localized: "Send without attachment?", bundle: .module)
        case .externalRecipients:
            return String(localized: "Send to external recipients?", bundle: .module)
        case .missingAttachmentAndExternalRecipients:
            return String(localized: "Send to external recipients without an attachment?", bundle: .module)
        }
    }

    var message: String {
        switch self {
        case .missingAttachment:
            return String(localized: "This draft mentions an attachment, but no file is attached.", bundle: .module)
        case .externalRecipients:
            return String(localized: "Some recipients are outside this account's email domain.", bundle: .module)
        case .missingAttachmentAndExternalRecipients:
            return Self.missingAttachment.message + "\n\n" + Self.externalRecipients.message
        }
    }
}

enum ComposeSendGuardPolicy {
    static func warning(
        for snapshot: ComposeSendGuardSnapshot,
        preferences: ComposeSendGuardPreferences
    ) -> ComposeSendGuardWarning? {
        let missing = preferences.attachmentReminderEnabled && !snapshot.hasAttachments
            && mentionsAttachment(subject: snapshot.subject, bodyText: snapshot.bodyText)
        let external = preferences.externalRecipientWarningEnabled && hasExternalRecipient(snapshot)
        // Send Anyway acknowledges one alert before the undo countdown. Include every enabled reason.
        switch (missing, external) {
        case (true, true): return .missingAttachmentAndExternalRecipients
        case (true, false): return .missingAttachment
        case (false, true): return .externalRecipients
        case (false, false): return nil
        }
    }

    private static func mentionsAttachment(subject: String, bodyText: String) -> Bool {
        let text = "\(subject)\n\(bodyText)".lowercased()
        if ["attach", "enclosed", "enclosing"].contains(where: { text.contains($0) }) { return true }
        let norwegian = #"\b(?:vedlegg(?:et|ene|a)?|vedlagte?|(?:legg|legger|lagt)[ \t]+ved)\b"#
        return text.range(of: norwegian, options: .regularExpression) != nil
    }

    private static func hasExternalRecipient(_ snapshot: ComposeSendGuardSnapshot) -> Bool {
        guard let senderDomain = domain(from: snapshot.fromEmail) else { return false }
        let recipients = snapshot.to + snapshot.cc + snapshot.bcc
        return recipients.contains { recipient in
            guard let recipientDomain = domain(from: recipient) else { return false }
            return recipientDomain != senderDomain
        }
    }

    private static func domain(from value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let address: String
        if let start = trimmed.lastIndex(of: "<"),
           let end = trimmed[start...].firstIndex(of: ">") {
            address = String(trimmed[trimmed.index(after: start) ..< end])
        } else {
            address = trimmed
        }

        guard let atIndex = address.lastIndex(of: "@") else { return nil }
        let domain = address[address.index(after: atIndex)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return domain.isEmpty ? nil : domain
    }
}

/// Orders a Send press: the send warnings come first, then the Undo Send
/// countdown, so the countdown is the last step before the message leaves.
/// Checking only after the countdown showed the warning once the wait was
/// over, and its Send Anyway then sent at once with no undo window.
enum ComposeSendStart {
    /// Checks the send warnings, then starts the countdown.
    /// - Parameters:
    ///   - bypassingSendGuard: true once the person confirmed a warning.
    ///   - snapshot: reads the draft's current recipients, text and attachments.
    ///   - preferences: the person's send-warning settings.
    ///   - warn: shows a warning instead of starting the countdown.
    ///   - beginCountdown: runs the Undo Send countdown, then calls its argument.
    ///   - send: sends the message. Its argument is true when the draft is
    ///     unchanged since the check, so the warnings need not run again.
    @MainActor
    static func start(
        bypassingSendGuard: Bool,
        snapshot: @escaping @MainActor () -> ComposeSendGuardSnapshot,
        preferences: ComposeSendGuardPreferences,
        warn: @MainActor (ComposeSendGuardWarning) -> Void,
        beginCountdown: @MainActor (_ send: @escaping @MainActor () async -> Void) -> Void,
        send: @escaping @MainActor (_ skipsSendGuard: Bool) async -> Void
    ) {
        let checked = snapshot()
        if !bypassingSendGuard,
           let warning = ComposeSendGuardPolicy.warning(for: checked, preferences: preferences) {
            warn(warning)
            return
        }
        beginCountdown {
            await send(snapshot() == checked)
        }
    }
}
