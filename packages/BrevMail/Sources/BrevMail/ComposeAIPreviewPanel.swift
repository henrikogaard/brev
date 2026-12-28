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

/// What AI Writer suggests, below the message until the person uses it or
/// closes it. It names the service the text went to and shows what the
/// suggestion answers. Only its buttons change the message.
struct ComposeAIPreviewPanel<Actions: View>: View {
    @Environment(\.brevTheme) private var theme

    private let preview: ComposeAIPreviewState
    private let isDocked: Bool
    private let horizontalInset: CGFloat
    private let actions: Actions

    /// Creates the panel.
    /// - Parameters:
    ///   - isDocked: The docked reply has a fixed height, so the suggestion
    ///     takes what the rest of the panel leaves.
    ///   - horizontalInset: The margin of the header fields and the message.
    ///   - actions: The buttons under the suggestion.
    init(
        preview: ComposeAIPreviewState,
        isDocked: Bool,
        horizontalInset: CGFloat,
        @ViewBuilder actions: () -> Actions
    ) {
        self.preview = preview
        self.isDocked = isDocked
        self.horizontalInset = horizontalInset
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            header
            content
            actions
                .padding(.top, BrevSpacing.xs)
        }
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, isDocked ? BrevSpacing.md : BrevSpacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: BrevSpacing.md) {
                title
                Spacer(minLength: 0)
                service
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                title
                service
            }
        }
    }

    private var title: some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "sparkles")
                .foregroundStyle(theme.accent.color)
                .accessibilityHidden(true)
            Text(verbatim: preview.title)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
        }
        .brevFont(.headline)
    }

    private var service: some View {
        Text(verbatim: preview.providerLabel)
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)
    }

    @ViewBuilder
    private var content: some View {
        switch preview.phase {
        case .loading:
            HStack(spacing: BrevSpacing.sm) {
                ProgressView()
                    .controlSize(.small)
                Text("Writing a suggestion…", bundle: .module)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .accessibilityElement(children: .combine)
        case .success(let text):
            if let reference = preview.reference {
                block(reference.title) {
                    Text(verbatim: reference.text)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(isDocked ? 2 : 3)
                }
                block(String(localized: "Suggestion", bundle: .module)) { suggestion(text) }
            } else {
                suggestion(text)
            }
        case .failure(let message):
            BrevInlineStatus(message: message, tone: .danger, lineLimit: 3)
                .brevInlineStatusPlacement(.form)
        }
    }

    private func block(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(verbatim: title)
                .brevFont(.caption)
                .foregroundStyle(theme.textTertiary.color)
            content()
        }
    }

    private func suggestion(_ text: String) -> some View {
        ComposeFittedHeight(
            minimum: InlineReplyPreviewLayout.previewTextMinHeight(isInline: isDocked) ?? 0,
            maximum: InlineReplyPreviewLayout.previewTextMaxHeight(isInline: isDocked)
        ) {
            ScrollView {
                Text(verbatim: text)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// The buttons under a suggestion, in the order of Brev's dialogs: extra ones
/// first, the main one last. Where they don't fit on one line, the two that
/// change the message come first and share the width.
struct ComposeAIPreviewActions: View {
    let preview: ComposeAIPreviewState
    let canReplace: Bool
    /// `nil` when there is no place in the message to insert at.
    let canInsert: Bool?
    let canRetry: Bool
    let onReplace: () -> Void
    let onInsert: () -> Void
    let onCopy: () -> Void
    let onRetry: () -> Void
    let onCancel: () -> Void

    var body: some View {
        switch preview.phase {
        case .loading:
            HStack(spacing: BrevSpacing.sm) {
                Spacer(minLength: 0)
                cancel()
            }
        case .failure:
            HStack(spacing: BrevSpacing.sm) {
                Spacer(minLength: 0)
                cancel()
                retry(style: .primary)
            }
        case .success:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: BrevSpacing.sm) {
                    copy()
                    retry()
                    Spacer(minLength: BrevSpacing.lg)
                    cancel()
                    insert()
                    replace()
                }
                VStack(spacing: BrevSpacing.sm) {
                    HStack(spacing: BrevSpacing.sm) {
                        replace(expands: true)
                        insert(expands: true)
                    }
                    HStack(spacing: BrevSpacing.sm) {
                        copy()
                        retry()
                        Spacer(minLength: 0)
                        cancel()
                    }
                }
                VStack(spacing: BrevSpacing.sm) {
                    replace(expands: true)
                    insert(expands: true)
                    copy(expands: true)
                    retry(expands: true)
                    cancel(expands: true)
                }
            }
        }
    }

    private func replace(expands: Bool = false) -> some View {
        BrevButton(
            verbatim: preview.replaceActionTitle,
            style: .primary,
            size: .compact,
            expands: expands,
            action: onReplace
        )
        .disabled(!canReplace)
    }

    @ViewBuilder
    private func insert(expands: Bool = false) -> some View {
        if let canInsert {
            BrevButton(
                verbatim: String(localized: "Insert at Cursor", bundle: .module),
                style: .secondary,
                size: .compact,
                expands: expands,
                action: onInsert
            )
            .disabled(!canInsert)
        }
    }

    private func copy(expands: Bool = false) -> some View {
        BrevButton(
            verbatim: String(localized: "Copy", bundle: .module),
            style: .secondary,
            size: .compact,
            expands: expands,
            action: onCopy
        )
    }

    private func retry(style: BrevButtonStyle = .secondary, expands: Bool = false) -> some View {
        BrevButton(
            verbatim: String(localized: "Try Again", bundle: .module),
            style: style,
            size: .compact,
            expands: expands,
            action: onRetry
        )
        .disabled(!canRetry)
    }

    private func cancel(expands: Bool = false) -> some View {
        BrevButton(
            verbatim: String(localized: "Cancel", bundle: .module),
            style: .secondary,
            size: .compact,
            expands: expands,
            action: onCancel
        )
    }
}

/// Gives a scrolling text the height of its content, but never more than the
/// limit or than there is room for.
struct ComposeFittedHeight: Layout {
    /// The least height, for long text in little room.
    let minimum: CGFloat
    /// The most height, however much room there is.
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let wanted = min(ideal.height, maximum)
        let height = min(wanted, max(proposal.height ?? wanted, minimum))
        return CGSize(width: proposal.width ?? ideal.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
