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

/// Non-blocking import/sync affordance for the mailbox workspace chrome.
struct ImportProgressBanner: View {
    #if os(macOS)
    @Environment(\.brevTheme) private var theme
    #endif

    let presentation: ImportProgressBannerPresentation
    let onAction: (() -> Void)?

    var body: some View {
        Group {
            #if os(macOS)
            band
            #else
            notice
            #endif
        }
        .modifier(BannerAccessibility(presentation: presentation))
    }

    #if os(macOS)
    /// A band across the window.
    @ViewBuilder
    private var band: some View {
        if let action = presentation.action, let onAction {
            BrevInlineStatus(
                message: [presentation.title, presentation.message].compactMap(\.self).joined(separator: ". "),
                tone: tone,
                actionTitle: actionTitle(for: action),
                onAction: onAction
            )
        } else {
            HStack(spacing: BrevSpacing.sm) {
                Group {
                    if let fraction = presentation.progressFraction {
                        ProgressView(value: min(max(fraction, 0), 1)).progressViewStyle(.circular)
                    } else {
                        ProgressView()
                    }
                }
                .controlSize(.small)
                .tint(theme.accent.color)
                Text(presentation.title)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize()
                if let message = presentation.message {
                    Text(message)
                        .foregroundStyle(theme.textSecondary.color)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                if let completed = presentation.progressCompleted, let total = presentation.progressTotal, total > 0 {
                    Text(verbatim: "\(completed)/\(total)")
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .lineLimit(1)
            .brevFont(.callout)
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, 6)
            .background(theme.groupFill)
            .background(theme.bgPrimary.color)
            .overlay(alignment: .bottom) { BrevDivider() }
        }
    }

    #else
    /// The same notice as everywhere else in the app.
    @ViewBuilder
    private var notice: some View {
        if let action = presentation.action, let onAction {
            BrevNotice(presentation.title, detail: presentation.message, tone: tone) {
                BrevButton(verbatim: actionTitle(for: action), style: .secondary, size: .compact, action: onAction)
            }
        } else {
            BrevNotice(
                presentation.title,
                detail: presentation.message,
                systemImage: "arrow.down.circle",
                tone: tone,
                isBusy: presentation.showsDeterminateProgress && presentation.progressFraction == nil,
                progress: presentation.showsDeterminateProgress ? presentation.progressFraction : nil
            )
        }
    }

    #endif

    private var tone: BrevInlineStatusTone {
        switch presentation.style {
        case .info: .info
        case .warning: .warning
        case .error: .danger
        }
    }

    private func actionTitle(for action: ImportProgressBannerAction) -> String {
        switch action {
        case .retry:
            return String(localized: "Try Again", bundle: .module)
        case .reauthenticate:
            return String(localized: "Sign In Again", bundle: .module)
        }
    }
}

/// Groups the banner for VoiceOver. A banner with a repair button keeps the
/// button a separate element (`.combine` would swallow it); informational
/// banners read as a single labelled element.
private struct BannerAccessibility: ViewModifier {
    let presentation: ImportProgressBannerPresentation

    func body(content: Content) -> some View {
        switch presentation.accessibilityGrouping {
        case .combine:
            content
                .accessibilityElement(children: .combine)
                .accessibilityLabel(presentation.accessibilityLabel)
        case .keepActionSeparate:
            content
                .accessibilityElement(children: .contain)
        }
    }
}
