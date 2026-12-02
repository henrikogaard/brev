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

import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

/// Compact pending-sync pill rendered on cached Calendar, Contacts, and Tasks
/// items that have an un-replayed offline write waiting in the queue.
struct PIMPendingSyncBadge: View {
    @Environment(\.brevTheme) private var theme

    var body: some View {
        Label(
            String(localized: "Pending sync", bundle: .module),
            systemImage: "icloud.and.arrow.up"
        )
        .brevFont(.caption)
        .foregroundStyle(theme.warning.color)
        .padding(.horizontal, BrevSpacing.xs)
        .padding(.vertical, BrevSpacing.xxs)
        .background(
            Capsule().fill(theme.bgSecondary.color)
        )
        .accessibilityElement(children: .combine)
    }
}

/// Inline status banner showing pending offline PIM writes and surfaced HTTP
/// 412 replay conflicts with explicit Retry and Discard controls.
struct PIMOfflineQueueBanner: View {
    @Environment(\.brevTheme) private var theme

    let pendingCount: Int
    let conflicts: [PIMOfflineWriteConflict]
    let onRetryPending: () -> Void
    let onRetryConflict: (PIMOfflineWriteConflict) -> Void
    let onDiscardConflict: (PIMOfflineWriteConflict) -> Void

    var body: some View {
        if pendingCount > 0 || !conflicts.isEmpty {
            VStack(spacing: 0) {
                if pendingCount > 0 {
                    pendingStrip
                }
                ForEach(conflicts) { conflict in
                    conflictStrip(conflict)
                }
            }
        }
    }

    private var pendingStrip: some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "icloud.and.arrow.up")
                .accessibilityHidden(true)
            Text(pendingSummaryText)
                .brevFont(.caption)
            Spacer(minLength: BrevSpacing.sm)
            Button(
                String(localized: "Retry", bundle: .module),
                action: onRetryPending
            )
            .buttonStyle(.borderless)
            .brevFont(.caption)
        }
        .foregroundStyle(theme.warning.color)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .background(theme.bgSecondary.color)
        .accessibilityElement(children: .contain)
    }

    private func conflictStrip(
        _ conflict: PIMOfflineWriteConflict
    ) -> some View {
        HStack(alignment: .top, spacing: BrevSpacing.sm) {
            Image(systemName: "exclamationmark.triangle")
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                if !conflict.operation.itemTitle.isEmpty {
                    Text(conflict.operation.itemTitle)
                        .brevFont(.caption)
                        .fontWeight(.semibold)
                }
                Text(conflict.message)
                    .brevFont(.caption)
            }
            Spacer(minLength: BrevSpacing.sm)
            HStack(spacing: BrevSpacing.sm) {
                Button(String(localized: "Retry", bundle: .module)) {
                    onRetryConflict(conflict)
                }
                .buttonStyle(.borderless)
                .brevFont(.caption)
                Button(
                    String(localized: "Discard", bundle: .module),
                    role: .destructive
                ) {
                    onDiscardConflict(conflict)
                }
                .buttonStyle(.borderless)
                .brevFont(.caption)
            }
        }
        .foregroundStyle(theme.danger.color)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .background(theme.bgSecondary.color)
        .accessibilityElement(children: .contain)
    }

    private var pendingSummaryText: String {
        if pendingCount == 1 {
            return String(
                localized: "1 offline change waiting to sync",
                bundle: .module
            )
        }
        return String(
            localized: "\(pendingCount) offline changes waiting to sync",
            bundle: .module
        )
    }
}
