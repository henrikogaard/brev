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
import BrevDesign
import BrevSettings
import BrevThemes
import Foundation
import SwiftUI

/// Ephemeral in-memory sign-in code match for message-list, reader, and Today
/// surfaces (#239, ADR-0088 §7). Never `Codable`, never logged, and always
/// redacted in default descriptions and mirrors.
public struct SignInCodeSurfaceMatch: Equatable, Sendable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable {
    public let code: String
    public let sender: String
    public let sentAt: Date
    public let messageID: MessageHeader.ID
    public let folderID: Folder.ID
    public let sourceID: MailSourceID?

    public init(
        code: String,
        sender: String,
        sentAt: Date,
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        sourceID: MailSourceID?
    ) {
        self.code = code
        self.sender = sender
        self.sentAt = sentAt
        self.messageID = messageID
        self.folderID = folderID
        self.sourceID = sourceID
    }

    public var description: String { "SignInCodeSurfaceMatch(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

/// Opt-in-gated local extractor for sign-in code chips/cards in message list,
/// reader, and Today (#239, ADR-0088 §2). Performs zero detection unless
/// `codesEnabled` is true for the account.
public enum SignInCodeSurfacePolicy {
    public static func headerCode(
        for header: MessageHeader,
        sourceID: MailSourceID?,
        accountID: String,
        settings: SignInCodeSettings
    ) -> SignInCodeSurfaceMatch? {
        guard settings.accountOverrides[accountID]?.codesEnabled == true else { return nil }
        let code = detectCode(in: header.subject)
            ?? detectCode(in: header.snippet)
            ?? detectCode(in: "\(header.subject)\n\(header.snippet)")
        guard let code else { return nil }
        return SignInCodeSurfaceMatch(
            code: code,
            sender: header.from.displayName,
            sentAt: header.date,
            messageID: header.id,
            folderID: header.folderID,
            sourceID: sourceID
        )
    }

    public static func bodyCode(
        plainText: String?,
        header: MessageHeader,
        sourceID: MailSourceID?,
        accountID: String,
        settings: SignInCodeSettings
    ) -> SignInCodeSurfaceMatch? {
        guard settings.accountOverrides[accountID]?.codesEnabled == true else { return nil }
        if let plainText, let code = detectCode(in: plainText) {
            return SignInCodeSurfaceMatch(
                code: code,
                sender: header.from.displayName,
                sentAt: header.date,
                messageID: header.id,
                folderID: header.folderID,
                sourceID: sourceID
            )
        }
        return headerCode(for: header, sourceID: sourceID, accountID: accountID, settings: settings)
    }

    /// Returns the newest non-expired sign-in code for Today (#239).
    public static func newestActiveCode(
        headers: [MessageHeader],
        sourceID: MailSourceID?,
        accountID: String,
        settings: SignInCodeSettings,
        now: Date = Date()
    ) -> SignInCodeSurfaceMatch? {
        guard settings.accountOverrides[accountID]?.codesEnabled == true else { return nil }
        let sorted = headers.sorted { $0.date > $1.date }
        for header in sorted {
            guard !SignInCodePresentationFormat.isProbablyExpired(sentAt: header.date, now: now) else {
                continue
            }
            if let match = headerCode(for: header, sourceID: sourceID, accountID: accountID, settings: settings) {
                return match
            }
        }
        return nil
    }

    private static func detectCode(in text: String) -> String? {
        guard !text.isEmpty,
              case .code(let code) = SignInCodeDetector.detect(in: text) else { return nil }
        return code
    }
}

private extension View {
    /// Turns “Copied” back into the button after a moment.
    func clearsCopied(_ copied: Binding<Bool>) -> some View {
        task(id: copied.wrappedValue) {
            guard copied.wrappedValue else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied.wrappedValue = false
        }
    }
}

/// Compact chip shown under the subject in a message-list row (#239).
struct SignInCodeListChip: View {
    @Environment(\.brevTheme) private var theme
    let code: String
    let pasteboard: any SignInCodePasteboardWriting
    @State private var copied = false

    init(
        code: String,
        pasteboard: any SignInCodePasteboardWriting = SystemSignInCodePasteboard()
    ) {
        self.code = code
        self.pasteboard = pasteboard
    }

    var body: some View {
        Button {
            _ = pasteboard.writeConcealed(code)
            copied = true
        } label: {
            HStack(spacing: BrevSpacing.xs) {
                Text(verbatim: SignInCodePresentationFormat.groupedCode(code))
                    .fontWeight(.semibold)
                    .monospaced()
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .imageScale(.small)
            }
            #if os(macOS)
            .brevFont(.caption)
            #else
            .brevFont(.subheadline)
            #endif
            .foregroundStyle(theme.textPrimary.color)
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.vertical, BrevSpacing.xxs)
            .background(theme.textPrimary.color.opacity(0.07), in: Capsule())
            #if os(iOS)
                // The chip stays small in the row, and a finger still hits it.
                .contentShape(Rectangle().inset(by: -10))
            #endif
        }
        .buttonStyle(.plain)
        .clearsCopied($copied)
        .accessibilityLabel(copied ? Text("Copied", bundle: .module) : Text("Copy Code", bundle: .module))
    }
}

/// A sign-in code to read and copy: what it is, the code itself, and one button.
private struct SignInCodeCard: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    let title: String
    let code: String
    var note: String?
    let pasteboard: any SignInCodePasteboardWriting
    @State private var copied = false

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.sm))
            : AnyLayout(HStackLayout(spacing: BrevSpacing.md))
        layout {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: title)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                Text(verbatim: SignInCodePresentationFormat.groupedCode(code))
                    .font(.system(.title2, design: .monospaced, weight: .semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .textSelection(.enabled)
                if let note {
                    Text(verbatim: note)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            BrevButton(
                verbatim: copied
                    ? String(localized: "Copied", bundle: .module)
                    : String(localized: "Copy Code", bundle: .module),
                systemImage: copied ? "checkmark" : "doc.on.doc",
                size: .compact
            ) {
                _ = pasteboard.writeConcealed(code)
                copied = true
            }
            .fixedSize()
            .clearsCopied($copied)
        }
        .padding(BrevSpacing.md)
        .brevQuietSurface(cornerRadius: BrevRadius.lg)
    }
}

/// Reader banner above the message body showing a detected sign-in code (#239).
struct SignInCodeReaderCard: View {
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    let match: SignInCodeSurfaceMatch
    let now: Date
    let pasteboard: any SignInCodePasteboardWriting

    init(
        match: SignInCodeSurfaceMatch,
        now: Date = Date(),
        pasteboard: any SignInCodePasteboardWriting = SystemSignInCodePasteboard()
    ) {
        self.match = match
        self.now = now
        self.pasteboard = pasteboard
    }

    var body: some View {
        let time = Self.formattedSentTime(match.sentAt, locale: locale, timeZone: timeZone)
        SignInCodeCard(
            title: SignInCodePresentationFormat.isProbablyExpired(sentAt: match.sentAt, now: now)
                ? String(localized: "Sign-in code · probably expired", bundle: .module)
                : String(localized: "Sign-in code", bundle: .module),
            code: match.code,
            note: String(localized: "Sent at \(time). Codes usually stop working after a few minutes.", bundle: .module),
            pasteboard: pasteboard
        )
    }

    private static func formattedSentTime(_ date: Date, locale: Locale, timeZone: TimeZone) -> String {
        var style = Date.FormatStyle.dateTime.hour().minute().locale(locale)
        style.timeZone = timeZone
        return date.formatted(style)
    }
}

/// Today-page banner for the newest non-expired sign-in code (#239).
struct TodaySignInCodeCard: View {
    let match: SignInCodeSurfaceMatch
    let pasteboard: any SignInCodePasteboardWriting

    init(
        match: SignInCodeSurfaceMatch,
        pasteboard: any SignInCodePasteboardWriting = SystemSignInCodePasteboard()
    ) {
        self.match = match
        self.pasteboard = pasteboard
    }

    var body: some View {
        SignInCodeCard(
            title: String(localized: "Sign-in code from \(match.sender)", bundle: .module),
            code: match.code,
            pasteboard: pasteboard
        )
    }
}
