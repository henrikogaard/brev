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

import BrevDesign
import BrevThemes
import SwiftUI

/// The message a task or meeting is made from, in one row: who sent it, what it
/// is about and when it came, and what is saved with the task or meeting.
struct MessageHandoffCard: View {
    @Environment(\.brevTheme) private var theme
    let source: MessageHandoffSource
    /// Whether the start of the message's text is saved too.
    var savesPreview = false
    /// More that is saved, for example who takes part.
    var detail: String?

    var body: some View {
        #if os(macOS)
        content
            .padding(BrevSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .brevQuietSurface()
        #else
        content
        #endif
    }

    private var content: some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
            Image(systemName: "envelope")
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: source.sender)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                if !source.subject.isEmpty {
                    Text(verbatim: source.subject)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                Text(verbatim: footnote)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, BrevSpacing.xxs)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var footnote: String {
        [
            savesPreview && !source.preview.isEmpty
                ? String(
                    localized: "Sender, date, the start of the text and a link to this message are saved in the notes.",
                    bundle: .module
                )
                : String(localized: "Sender, date and a link to this message are saved in the notes.", bundle: .module),
            detail
        ]
        .compactMap { $0 }
        .joined(separator: " ")
    }
}
