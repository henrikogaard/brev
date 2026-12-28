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

/// Shared compact progress and coverage feedback for folder and unified searches.
struct MailSearchStatusView: View {
    @Environment(\.brevTheme) private var theme
    let progress: MailSearchProgressState
    let checksAttachments: Bool
    let leadingInset: CGFloat
    let retry: () -> Void

    init(
        progress: MailSearchProgressState,
        checksAttachments: Bool,
        leadingInset: CGFloat = BrevSpacing.lg,
        retry: @escaping () -> Void
    ) {
        self.progress = progress
        self.checksAttachments = checksAttachments
        self.leadingInset = leadingInset
        self.retry = retry
    }

    private var title: String {
        if progress.sourceCount == 0 { return String(localized: "No mailboxes searched", bundle: .module) }
        if progress.hasFailure,
           progress.isSearching { return String(localized: "Searching remaining mailboxes…", bundle: .module) }
        if progress.hasFailure { return String(localized: "Search incomplete", bundle: .module) }
        if progress.isSearching {
            return progress.cachedSourceCount > 0
                ? String(localized: "Showing matches on this device · Searching the server…", bundle: .module)
                : String(localized: "Searching…", bundle: .module)
        }
        if progress.unverifiedSourceCount > 0 { return String(
            localized: "Search finished · Some results may be missing",
            bundle: .module
        ) }
        if progress.cachedSourceCount == progress.sourceCount { return String(
            localized: "Only mail on this device",
            bundle: .module
        ) }
        if progress.cachedSourceCount > 0 { return String(
            localized: "Some results only cover mail on this device",
            bundle: .module
        ) }
        return String(localized: "Search finished", bundle: .module)
    }

    private var detail: String? {
        if progress.isSearching, checksAttachments {
            return String(
                localized: "Brev goes through the messages one page at a time and may download data.",
                bundle: .module
            )
        }
        if progress.hasFailure {
            return progress.isSearching
                ? String(
                    localized: "Some results couldn't be loaded. Brev is still searching the other mailboxes.",
                    bundle: .module
                )
                : String(localized: "Some results couldn't be loaded. Search again.", bundle: .module)
        }
        if !progress.isSearching, progress.unverifiedSourceCount > 0 {
            return String(
                localized: "Brev can't be sure that every message was searched. Search again, or search for something more specific.",
                bundle: .module
            )
        }
        if !progress.isSearching, progress.cachedSourceCount > 0 {
            return String(localized: "These results only cover mail on this device.", bundle: .module)
        }
        return nil
    }

    var body: some View {
        #if os(macOS)
        if progress.hasPartialResults {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                Text(title)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                if progress.canRetry {
                    Button(action: retry) {
                        Text("Try Again", bundle: .module)
                    }
                    .buttonStyle(.borderless)
                    .fixedSize()
                    .foregroundStyle(theme.accent.color)
                    .accessibilityLabel(String(localized: "Retry search", bundle: .module))
                }
            }
            .padding(.leading, leadingInset)
            .padding(.trailing, BrevSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, BrevSpacing.xs)
            .accessibilityElement(children: .contain)
        }
        #else
        HStack(alignment: .top, spacing: BrevSpacing.sm) {
            if progress.isSearching {
                ProgressView().controlSize(.small).tint(theme.accent.color)
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(title).foregroundStyle(theme.textPrimary.color)
                if let detail { Text(detail).foregroundStyle(theme.textSecondary.color) }
            }
            .brevFont(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            if progress.canRetry {
                Button(action: retry) {
                    Text("Try Again", bundle: .module)
                    #if os(iOS)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    #endif
                }
                .buttonStyle(.borderless)
                // Preserve the action's width when the split view probes a
                // narrow layout; the explanation wraps in the remaining space.
                .fixedSize()
                .foregroundStyle(theme.accent.color)
                .accessibilityLabel(String(localized: "Retry search", bundle: .module))
            }
        }
        #if os(iOS)
        // A footnote under the results, not a band: no fill, no extra padding.
        .padding(.horizontal, BrevSpacing.lg)
        .padding(.vertical, BrevSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        #else
        .padding(.horizontal, BrevSpacing.lg)
        .padding(.vertical, BrevSpacing.sm)
        .accessibilityElement(children: .contain)
        #endif
        #endif
    }
}
