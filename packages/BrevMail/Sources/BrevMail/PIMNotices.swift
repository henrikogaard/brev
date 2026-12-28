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

/// What went wrong in Calendar, Contacts and Tasks, in words for the user.
enum PIMProblem {
    /// `summary`, then the reason. When the server never answered, the change may be saved after all.
    /// The error says so itself, and “Couldn't save” would contradict it.
    static func saving(_ summary: String, _ error: any Error) -> String {
        switch error as? PIMWriteInterruption {
        case .outcomeUnknown, .serverError: error.localizedDescription
        default: summary.explained(by: error)
        }
    }

    /// Why each account that couldn't sync isn't up to date. The account keeps the reason, so a sync
    /// that failed in the background counts too.
    static func syncFailures(of sources: [PIMSource], lastSyncAt: Date?) -> [String] {
        sources.compactMap { source in
            guard let reason = source.statusDetail, !reason.isEmpty, let summary = summary(of: source) else { return nil }
            let text = summary.explained(by: reason)
            // With several accounts the last sync can be that of another one.
            guard sources.count == 1, let lastSyncAt else { return text }
            return text + " " + String(
                localized: "Last updated \(lastSyncAt.formatted(.relative(presentation: .named))).", bundle: .module
            )
        }
    }

    /// A sync that stopped so early that the account doesn't know about it. `nil` when `syncFailures` tells it.
    static func unsavedSyncFailure(of source: PIMSource, reason: String) -> String? {
        guard syncFailures(of: [source], lastSyncAt: nil).isEmpty else { return nil }
        return String(localized: "Couldn't sync \(source.displayName).", bundle: .module).explained(by: reason)
    }

    private static func summary(of source: PIMSource) -> String? {
        switch source.status {
        case .failed, .authenticationRequired:
            String(localized: "Couldn't sync \(source.displayName).", bundle: .module)
        case .ready:
            String(localized: "Couldn't sync everything in \(source.displayName).", bundle: .module)
        case .connecting, .syncing, .permissionLimited, .disconnected:
            nil
        }
    }
}

/// What to know before trusting the list under it, above Calendar, Contacts and Tasks: that it may
/// be out of date, and what went wrong.
struct PIMNotices: View {
    /// A source that failed, needs a sign-in or was disconnected still shows what was saved last.
    let isOutOfDate: Bool
    let lastSyncAt: Date?
    /// Why accounts couldn't sync. Says more than “May be out of date”, so it takes its place.
    var syncFailures: [String] = []
    /// Fetches everything again; `nil` when no source can.
    var onSync: (() -> Void)?
    /// `nil` entries are left out.
    let errors: [String?]
    /// Why a link could not be opened.
    var linkNotice: String?
    var onDismissLinkNotice: (() -> Void)?

    var body: some View {
        ForEach(Array(outOfDateTexts.enumerated()), id: \.offset) { index, text in
            let sync = index == 0 ? onSync : nil
            BrevInlineStatus(
                message: text,
                tone: .warning,
                actionTitle: sync == nil ? nil : String(localized: "Sync Now", bundle: .module),
                onAction: sync,
                lineLimit: nil
            )
        }
        ForEach(Array(errors.compactMap { $0 }.enumerated()), id: \.offset) { _, error in
            BrevInlineStatus(message: error, tone: .danger, lineLimit: nil)
        }
        if let linkNotice {
            BrevInlineStatus(message: linkNotice, tone: .warning, onDismiss: onDismissLinkNotice, lineLimit: nil)
        }
    }

    private var outOfDateTexts: [String] {
        if !syncFailures.isEmpty { return syncFailures }
        return isOutOfDate ? [Self.outOfDateText(lastSyncAt: lastSyncAt)] : []
    }

    static func outOfDateText(lastSyncAt: Date?) -> String {
        guard let lastSyncAt else { return String(localized: "May be out of date.", bundle: .module) }
        return String(
            localized: "May be out of date. Last updated \(lastSyncAt.formatted(.relative(presentation: .named))).",
            bundle: .module
        )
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
        if pendingCount > 0 {
            BrevInlineStatus(
                message: pendingSummaryText,
                tone: .info,
                actionTitle: String(localized: "Try Again", bundle: .module),
                onAction: onRetryPending,
                lineLimit: nil
            )
        }
        ForEach(conflicts) { conflictStrip($0) }
    }

    /// Both answers change what is saved, so they are buttons under the whole explanation.
    private func conflictStrip(_ conflict: PIMOfflineWriteConflict) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(theme.warning.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                if !conflict.operation.itemTitle.isEmpty {
                    Text(verbatim: conflict.operation.itemTitle)
                        .brevFont(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(theme.textPrimary.color)
                }
                Text(verbatim: conflict.message)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: BrevSpacing.sm) {
                    BrevButton("Try Again", style: .secondary, size: .compact, bundle: .module) {
                        onRetryConflict(conflict)
                    }
                    BrevButton("Discard", style: .destructive, size: .compact, bundle: .module) {
                        onDiscardConflict(conflict)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .background(theme.bgSecondary.color)
        .overlay(alignment: .bottom) { BrevDivider() }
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
