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

/// Something Ask Brev wants to do and the two ways to answer: a question as the
/// title, what it covers, and the buttons. Every proposal in the conversation
/// uses this frame.
struct AssistantCard<Content: View>: View {
    @Environment(\.brevTheme) private var theme

    let title: String
    /// `nil` when there is nothing to approve, only to close.
    let confirmTitle: String?
    let cancelTitle: String
    let isDestructive: Bool
    let canConfirm: Bool
    let isWorking: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @ViewBuilder let content: Content

    init(
        title: String,
        confirmTitle: String?,
        cancelTitle: String = String(localized: "Cancel", bundle: .module),
        isDestructive: Bool = false,
        canConfirm: Bool = true,
        isWorking: Bool = false,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void = {},
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.confirmTitle = confirmTitle
        self.cancelTitle = cancelTitle
        self.isDestructive = isDestructive
        self.canConfirm = canConfirm
        self.isWorking = isWorking
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            Text(verbatim: title)
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            content
                .disabled(isWorking)

            // Side by side where they fit, else under each other and equally wide.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: BrevSpacing.sm) {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    }
                    Spacer(minLength: 0)
                    cancelButton(expands: false)
                    confirmButton(expands: false)
                }
                VStack(spacing: BrevSpacing.sm) {
                    confirmButton(expands: true)
                    cancelButton(expands: true)
                }
            }
        }
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .assistantSurface()
    }

    private func cancelButton(expands: Bool) -> some View {
        BrevButton(verbatim: cancelTitle, style: .secondary, expands: expands, action: onCancel)
            .disabled(isWorking)
    }

    @ViewBuilder
    private func confirmButton(expands: Bool) -> some View {
        if let confirmTitle {
            BrevButton(
                verbatim: confirmTitle,
                style: isDestructive ? .destructive : .primary,
                expands: expands,
                action: onConfirm
            )
            .disabled(!canConfirm || isWorking)
        }
    }
}

extension View {
    /// The one surface for grouped things in the conversation: sources and proposals.
    func assistantSurface() -> some View {
        modifier(AssistantSurface())
    }
}

private struct AssistantSurface: ViewModifier {
    @Environment(\.brevTheme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous)
        content
            .background(theme.bgSecondary.color, in: shape)
            .overlay(shape.strokeBorder(theme.border.color, lineWidth: 0.5))
            .contentShape(shape)
    }
}

/// A line of a proposal: what it is, and its value under it.
struct AssistantCardFact: View {
    @Environment(\.brevTheme) private var theme

    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(verbatim: title)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            Text(verbatim: value)
                .brevFont(.callout)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Quiet explaining text inside a proposal.
struct AssistantCardNote: View {
    @Environment(\.brevTheme) private var theme

    let text: String

    var body: some View {
        Text(verbatim: text)
            .brevFont(.callout)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Some of the messages a proposal covers, and how many more there are.
struct AssistantCardMessages: View {
    @Environment(\.brevTheme) private var theme

    struct Row: Equatable {
        let subject: String
        var sender: String?
    }

    let rows: [Row]
    let total: Int

    /// More would push the buttons off a small screen.
    static let visibleRows = 3

    var body: some View {
        let shown = rows.prefix(Self.visibleRows)
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                        Image(systemName: "envelope")
                            .imageScale(.small)
                            .foregroundStyle(theme.textSecondary.color)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: row.subject)
                                .brevFont(.callout)
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(1)
                            if let sender = row.sender, !sender.isEmpty {
                                Text(verbatim: sender)
                                    .brevFont(.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if total > shown.count {
                    Text("and \(total - shown.count) more", bundle: .module)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
        }
    }
}

/// The field for the words that guard something that can't be undone.
struct AssistantPhraseField: View {
    @Environment(\.brevTheme) private var theme

    let phrase: String
    @Binding var text: String

    /// Whether what was typed is the phrase, letter for letter.
    static func matches(_ typed: String, phrase: String) -> Bool {
        typed.trimmingCharacters(in: .whitespacesAndNewlines) == phrase
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text("Type \(phrase) to confirm.", bundle: .module)
                .brevFont(.callout)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
            field.autocorrectionDisabled()
        }
    }

    private var field: some View {
        let name = String(localized: "Confirmation", bundle: .module)
        #if os(macOS)
        return BrevTextField(name, text: $text, prompt: phrase)
        #else
        return TextField(name, text: $text, prompt: Text(verbatim: phrase).foregroundStyle(theme.placeholderText.color))
            .textFieldStyle(.plain)
            .textInputAutocapitalization(.characters)
            .brevFont(.body)
            .foregroundStyle(theme.textPrimary.color)
            .padding(.horizontal, BrevSpacing.md)
            .frame(minHeight: BrevHitTarget.minimum)
            .accountSetupFieldSurface(theme: theme)
        #endif
    }
}
