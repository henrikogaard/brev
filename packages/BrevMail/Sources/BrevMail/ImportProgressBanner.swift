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
    private var band: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: BrevSpacing.sm) {
                if presentation.showsDeterminateProgress, presentation.progressFraction == nil {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }

                Text(presentation.title)
                    .brevFont(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)

                if let message = presentation.message {
                    Text(message)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 0)

                if let action = presentation.action, let onAction {
                    Button(actionTitle(for: action), action: onAction)
                        .buttonStyle(.borderless)
                        .brevFont(.caption)
                        .foregroundStyle(theme.accent.color)
                } else if let completed = presentation.progressCompleted,
                          let total = presentation.progressTotal,
                          total > 0 {
                    Text(verbatim: "\(completed)/\(total)")
                        .brevFont(.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.xs)

            if presentation.showsDeterminateProgress, let fraction = presentation.progressFraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(theme.accent.color)
                    .frame(height: 3)
                    .padding(.horizontal, BrevSpacing.md)
                    .padding(.bottom, BrevSpacing.xs)
            }
        }
        .background(backgroundColor)
        .overlay(alignment: .bottom) {
            BrevDivider()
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

    private var tone: BrevInlineStatusTone {
        switch presentation.style {
        case .info: .info
        case .warning: .warning
        case .error: .danger
        }
    }
    #endif

    private func actionTitle(for action: ImportProgressBannerAction) -> String {
        switch action {
        case .retry:
            return String(localized: "Try Again", bundle: .module)
        case .reauthenticate:
            return String(localized: "Sign In Again", bundle: .module)
        }
    }

    #if os(macOS)
    private var backgroundColor: Color {
        switch presentation.style {
        case .info:
            return theme.info.color.opacity(0.08)
        case .warning:
            return theme.warning.color.opacity(0.08)
        case .error:
            return theme.danger.color.opacity(0.08)
        }
    }
    #endif
}

/// Groups the banner for VoiceOver. A banner with a repair button keeps the
/// button a separate element (`.combine` would swallow it); informational
/// banners read as a single labelled element. macOS keeps the combined form.
private struct BannerAccessibility: ViewModifier {
    let presentation: ImportProgressBannerPresentation

    func body(content: Content) -> some View {
        #if os(iOS)
        switch presentation.accessibilityGrouping {
        case .combine:
            content
                .accessibilityElement(children: .combine)
                .accessibilityLabel(presentation.accessibilityLabel)
        case .keepActionSeparate:
            content
                .accessibilityElement(children: .contain)
        }
        #else
        content
            .accessibilityElement(children: .combine)
            .accessibilityLabel(presentation.accessibilityLabel)
        #endif
    }
}
