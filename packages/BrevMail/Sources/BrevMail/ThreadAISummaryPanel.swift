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
import BrevThemes
import SwiftUI

/// The summary the reader asked for, above the messages it is about: the points,
/// what to do next and where it was written.
struct ThreadAISummaryPanel: View {
    @Environment(\.brevTheme) private var theme

    let state: ThreadAISummaryState
    /// `nil` when asking again can't help, for example after AI was turned off.
    var onRetry: (() -> Void)?
    /// Stops a summary that is being written, or puts a finished one away.
    var onClose: (() -> Void)?

    var body: some View {
        ReaderSummaryCard(
            footnotes: footnotes,
            closeLabel: state.isLoading
                ? String(localized: "Stop", bundle: .module)
                : String(localized: "Close", bundle: .module),
            onClose: onClose
        ) {
            switch state {
            case .loading:
                AssistantProgressRow(status: String(localized: "Reading the conversation…", bundle: .module))
            case .success(let summary):
                ReaderSummaryPoints(points: summary.summaryBullets)
                if !summary.nextActions.isEmpty {
                    Text("Next steps", bundle: .module)
                        .brevFont(.callout)
                        .fontWeight(.semibold)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.top, BrevSpacing.xs)
                        .accessibilityAddTraits(.isHeader)
                    ReaderSummaryPoints(points: summary.nextActions)
                }
            case .failure(let message, _):
                BrevInlineStatus(
                    message: message,
                    tone: .danger,
                    actionTitle: onRetry == nil ? nil : String(localized: "Try Again", bundle: .module),
                    onAction: onRetry,
                    lineLimit: nil
                )
                .brevInlineStatusPlacement(.form)
            }
        }
    }

    private var footnotes: [String] {
        switch state {
        case .loading(let service), .failure(_, let service): [service]
        case .success(let summary): [summary.contextNote, summary.providerLabel].compactMap(\.self)
        }
    }
}

/// The short summary Brev makes by itself on this device, with a mark when the
/// conversation is urgent or waits for an answer.
struct ProactiveThreadTriageCard: View {
    @Environment(\.brevTheme) private var theme

    let insight: ThreadTriageInsight

    var body: some View {
        ReaderSummaryCard(priority: insight.priority, footnotes: [insight.attribution]) {
            Text(verbatim: insight.summary)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

/// The one frame for a summary in the reader.
private struct ReaderSummaryCard<Content: View>: View {
    @Environment(\.brevTheme) private var theme

    var priority: ThreadTriagePriority = .normal
    let footnotes: [String]
    var closeLabel = ""
    var onClose: (() -> Void)?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.sm) {
                Image(systemName: "sparkles")
                    .foregroundStyle(theme.semanticAccent.color)
                    .accessibilityHidden(true)
                Text("Summary", bundle: .module)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                ProactiveTriagePriorityBadge(priority: priority, isSelected: false)
                Spacer(minLength: 0)
                if let onClose {
                    BrevIconButton(
                        systemName: "xmark",
                        verbatimLabel: closeLabel,
                        iconSize: 11,
                        macHitSize: 22,
                        action: onClose
                    )
                }
            }
            .brevFont(.headline)
            #if os(iOS)
                // The button's touch area is taller than the line it sits on.
                .frame(height: onClose == nil ? nil : 28)
            #endif

            content

            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                ForEach(footnotes, id: \.self) { AssistantCaption(text: $0) }
            }
        }
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .assistantSurface()
    }
}

/// Points under each other, with their text on one edge.
private struct ReaderSummaryPoints: View {
    @Environment(\.brevTheme) private var theme

    let points: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                    Text(verbatim: "•")
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHidden(true)
                    Text(AssistantAnswerFormatter.attributed(point))
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
        .brevFont(.body)
    }
}
