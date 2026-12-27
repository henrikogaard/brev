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
import BrevThemes
import SwiftUI
import Translation

/// A reader window has one translation target. Never use a message ID alone:
/// other accounts can have the same identifier.
@Observable
final class ReaderTranslationSelection {
    struct Target: Hashable {
        let source: MailSourceID
        let folder: Folder.ID
        let message: MessageHeader.ID

        init(_ header: MessageHeader, sourceID: MailSourceID?, accountID: String) {
            source = sourceID ?? MailSourceID(accountID: accountID, mailboxID: accountID)
            folder = header.folderID
            message = header.id
        }
    }

    var target: Target?
}

struct TranslateMessageButton: View {
    let selection: ReaderTranslationSelection
    let target: ReaderTranslationSelection.Target

    var body: some View {
        if #available(macOS 15, iOS 18, *) {
            let active = selection.target == target
            Button {
                selection.target = active ? nil : target
            } label: {
                Label(
                    active ? String(localized: "Show Original", bundle: .module)
                        : String(localized: "Translate Message", bundle: .module),
                    systemImage: "translate"
                )
            }
        }
    }
}

/// This text exists only in the reader, never in saved mail, replies or the search index.
struct ReaderTranslationText: Equatable, Sendable {
    let subject: String
    let body: String

    static func input(subject: String, plainText: String?, html: String?) async -> Self {
        let plain = plainText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = plain.isEmpty ? ComposeQuoteTextPolicy.htmlToPlainText(html ?? "") : plain
        return Self(subject: subject, body: text)
    }
}

struct TranslatedMessageText: View {
    @Environment(\.brevTheme) private var theme
    let text: ReaderTranslationText

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            if !text.subject.isEmpty {
                Text(verbatim: text.subject).brevFont(.headline)
            }
            Text(verbatim: text.body).brevFont(.body)
        }
        .foregroundStyle(theme.textPrimary.color)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@available(macOS 15, iOS 18, *)
struct ReaderTranslation: View {
    @Environment(\.brevTheme) private var theme
    let subject: String
    let plainText: String?
    let html: String?
    let onDismiss: () -> Void

    @State private var translated: ReaderTranslationText?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            Button(action: onDismiss) {
                Label(String(localized: "Show Original", bundle: .module), systemImage: "arrow.uturn.backward")
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.accent.color)
            if let translated {
                TranslatedMessageText(text: translated)
            } else if failed {
                Text("Translation unavailable. Check your language settings or show the original.", bundle: .module)
                    .foregroundStyle(theme.textSecondary.color)
            } else {
                ProgressView { Text("Translating…", bundle: .module) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .translationTask(source: nil, target: nil) { session in
            guard translated == nil, !failed else { return }
            let input = await ReaderTranslationText.input(subject: subject, plainText: plainText, html: html)
            guard !Task.isCancelled else { return }
            do {
                // Put the body first so language detection sees more than a short subject.
                let requests = [input.body, input.subject].enumerated().compactMap { index, text in
                    text.isEmpty ? nil : TranslationSession.Request(sourceText: text, clientIdentifier: String(index))
                }
                guard !requests.isEmpty else {
                    failed = true
                    return
                }
                let replies = try await session.translations(from: requests)
                guard !Task.isCancelled else { return }
                let body = replies.first { $0.clientIdentifier == "0" }?.targetText
                let title = replies.first { $0.clientIdentifier == "1" }?.targetText
                guard input.body.isEmpty || body != nil, input.subject.isEmpty || title != nil else {
                    failed = true
                    return
                }
                translated = ReaderTranslationText(subject: title ?? "", body: body ?? "")
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
