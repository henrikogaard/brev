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
import Foundation

/// User-visible import/sync phase while older mail or indexing continues.
enum ImportProgressPhase: String, Equatable, Sendable, CaseIterable {
    case connecting
    case backfillContinuing
    case indexCatchingUp
    case recoverableFailure
}

enum ImportProgressBannerStyle: Equatable, Sendable {
    case info
    case warning
    case error
}

/// The repair affordance a banner can offer. `.retry` re-runs sync for
/// transient failures; `.reauthenticate` opens the account reconnect flow
/// for a rejected credential.
enum ImportProgressBannerAction: Equatable, Sendable {
    case retry
    case reauthenticate
}

/// Non-blocking mailbox import/sync banner content derived from backend health.
struct ImportProgressBannerPresentation: Equatable, Sendable {
    let phase: ImportProgressPhase
    let title: String
    let message: String?
    let style: ImportProgressBannerStyle
    let showsDeterminateProgress: Bool
    let progressCompleted: Int?
    let progressTotal: Int?
    let progressFraction: Double?
    let action: ImportProgressBannerAction?
    let accessibilityLabel: String

    /// How VoiceOver should group the banner.
    enum AccessibilityGrouping: Equatable, Sendable {
        /// Title, message and progress read as one labelled element.
        case combine
        /// The repair button stays a separate, focusable element next to the
        /// message; combining would swallow it.
        case keepActionSeparate
    }

    var accessibilityGrouping: AccessibilityGrouping {
        action == nil ? .combine : .keepActionSeparate
    }
}

/// Maps `AccountSyncHealth` and folder-level sync ticks into mailbox chrome copy.
enum ImportProgressPresentation {
    static func resolve(
        health: AccountSyncHealth?,
        folderSyncProgress: MailSyncProgress?
    ) -> ImportProgressBannerPresentation? {
        guard let health else { return nil }

        if health.state == .authenticationRequired {
            return ImportProgressBannerPresentation(
                phase: .recoverableFailure,
                title: String(localized: "Sign-in required", bundle: .module),
                message: health.lastErrorDescription ?? String(
                    localized: "Reconnect this account to keep syncing mail.",
                    bundle: .module
                ),
                style: .warning,
                showsDeterminateProgress: false,
                progressCompleted: nil,
                progressTotal: nil,
                progressFraction: nil,
                action: .reauthenticate,
                accessibilityLabel: String(localized: "Sign-in required to continue syncing mail.", bundle: .module)
            )
        }

        if health.canRetryWithoutUserAction {
            if isCancellationNoise(health.lastErrorDescription) {
                // Superseded refresh/task cancel — not actionable sync failure.
            } else {
                return recoverableFailurePresentation(for: health)
            }
        }

        if let folderSyncProgress, folderSyncProgress.total > 0 {
            return backfillPresentation(
                health: health,
                completed: folderSyncProgress.completed,
                total: folderSyncProgress.total
            )
        }

        if isIndexing(health) {
            return indexCatchingUpPresentation(for: health)
        }

        if health.state == .offline, health.lastSuccessfulSyncAt == nil {
            return ImportProgressBannerPresentation(
                phase: .connecting,
                title: String(localized: "Connecting", bundle: .module),
                message: String(
                    localized: "Setting up your mailbox. Your mail appears here in a moment.",
                    bundle: .module
                ),
                style: .info,
                showsDeterminateProgress: false,
                progressCompleted: nil,
                progressTotal: nil,
                progressFraction: nil,
                action: nil,
                accessibilityLabel: String(localized: "Connecting to your mail account.", bundle: .module)
            )
        }

        if hasReadableCache(health), isBackgroundImportContinuing(health) {
            // Inbox is already usable — don't park a permanent "you can read
            // mail" tip over the mailbox chrome. Determinate download/index
            // banners and failures still surface via the branches above.
            return nil
        }

        if health.state == .healthy, case .ready = health.indexStatus {
            return nil
        }

        return nil
    }

    static func shouldPollFrequently(health: AccountSyncHealth?) -> Bool {
        guard let health else { return false }
        if health.canRetryWithoutUserAction { return true }
        if health.state == .authenticationRequired { return true }
        if isIndexing(health) { return true }
        if isBackgroundImportContinuing(health) { return true }
        if health.state == .offline, health.lastSuccessfulSyncAt == nil { return true }
        return false
    }

    /// Returns the next health poll delay, or `nil` when the account is idle
    /// and fully healthy. A healthy mailbox has no banner transition to watch,
    /// so keeping a 2-second timer alive only burns main-actor work.
    static func pollingIntervalNanoseconds(health: AccountSyncHealth?) -> UInt64? {
        guard let health else { return nil }
        if health.state == .healthy,
           !health.canRetryWithoutUserAction,
           health.lastErrorDescription == nil,
           case .ready = health.indexStatus {
            return nil
        }
        return shouldPollFrequently(health: health)
            ? 500_000_000
            : 10_000_000_000
    }

    private static func recoverableFailurePresentation(
        for health: AccountSyncHealth
    ) -> ImportProgressBannerPresentation {
        let title: String
        switch health.state {
        case .offline:
            title = String(localized: "Sync paused", bundle: .module)
        case .providerError:
            title = String(localized: "Sync interrupted", bundle: .module)
        case .degraded:
            title = String(localized: "Sync needs attention", bundle: .module)
        default:
            title = String(localized: "Sync interrupted", bundle: .module)
        }
        let message = health.lastErrorDescription
            ?? String(localized: "The mail on this device is still here. Try again when you're online.", bundle: .module)
        return ImportProgressBannerPresentation(
            phase: .recoverableFailure,
            title: title,
            message: message,
            style: .warning,
            showsDeterminateProgress: false,
            progressCompleted: nil,
            progressTotal: nil,
            progressFraction: nil,
            action: .retry,
            accessibilityLabel: "\(title). \(message)"
        )
    }

    private static func backfillPresentation(
        health: AccountSyncHealth,
        completed: Int,
        total: Int
    ) -> ImportProgressBannerPresentation {
        let clampedTotal = max(total, 1)
        let message = hasReadableCache(health)
            ? String(localized: "You can read available messages while Brev downloads the rest.", bundle: .module)
            : String(localized: "Brev is downloading your folders to this device.", bundle: .module)
        return ImportProgressBannerPresentation(
            phase: .backfillContinuing,
            title: String(localized: "Downloading mail", bundle: .module),
            message: message,
            style: .info,
            showsDeterminateProgress: true,
            progressCompleted: completed,
            progressTotal: total,
            progressFraction: Double(completed) / Double(clampedTotal),
            action: nil,
            accessibilityLabel: String(localized: "Downloading mail. \(completed) of \(total) folders complete.", bundle: .module)
        )
    }

    private static func indexCatchingUpPresentation(
        for health: AccountSyncHealth
    ) -> ImportProgressBannerPresentation {
        let fraction = indexProgressFraction(for: health)
        let detail = indexProgressDetail(for: health)
        let message = hasReadableCache(health)
            ? String(localized: "You can read your mail while Brev finishes.", bundle: .module)
            : detail
        return ImportProgressBannerPresentation(
            phase: .indexCatchingUp,
            title: String(localized: "Getting mail ready for search", bundle: .module),
            message: message,
            style: .info,
            showsDeterminateProgress: fraction != nil,
            progressCompleted: health.searchIndexProgress?.completedFolderCount,
            progressTotal: health.searchIndexProgress?.totalFolderCount,
            progressFraction: fraction,
            action: nil,
            accessibilityLabel: String(localized: "Getting mail ready for search. \(detail)", bundle: .module)
        )
    }

    private static func hasReadableCache(_ health: AccountSyncHealth) -> Bool {
        if health.lastSuccessfulSyncAt != nil { return true }
        if let metrics = health.localSearchIndexMetrics, metrics.indexedHeaderCount > 0 {
            return true
        }
        if case .ready = health.indexStatus { return true }
        if case .rebuilding = health.indexStatus { return true }
        return health.cacheSizeBytes > 0
    }

    /// Task cancellation surfaces as `Swift.CancellationError` localized text; it is not a sync outage.
    private static func isCancellationNoise(_ description: String?) -> Bool {
        guard let description else { return false }
        return description.lowercased().contains("cancellationerror")
    }

    private static func isIndexing(_ health: AccountSyncHealth) -> Bool {
        if health.state == .indexing { return true }
        if case .rebuilding = health.indexStatus { return true }
        return false
    }

    private static func isBackgroundImportContinuing(_ health: AccountSyncHealth) -> Bool {
        if isIndexing(health) { return true }
        if let snapshot = health.backgroundRefreshSnapshot, snapshot.deferredFolderCount > 0 {
            return true
        }
        if case .notBuilt = health.indexStatus, health.lastSuccessfulSyncAt != nil {
            return true
        }
        return false
    }

    private static func indexProgressFraction(for health: AccountSyncHealth) -> Double? {
        if let progress = health.searchIndexProgress, progress.totalFolderCount > 0 {
            return Double(progress.completedFolderCount) / Double(progress.totalFolderCount)
        }
        if case .rebuilding(let progress) = health.indexStatus, let progress {
            return min(max(progress, 0), 1)
        }
        return nil
    }

    private static func indexProgressDetail(for health: AccountSyncHealth) -> String {
        if let progress = health.searchIndexProgress, progress.totalFolderCount > 0 {
            return String(
                localized: "\(progress.completedFolderCount) of \(progress.totalFolderCount) folders are ready.",
                bundle: .module
            )
        }
        if case .rebuilding(let progress) = health.indexStatus, let progress {
            let percent = Int((min(max(progress, 0), 1) * 100).rounded())
            return String(localized: "\(percent) percent is ready.", bundle: .module)
        }
        return String(localized: "Brev is getting your mail ready for search.", bundle: .module)
    }
}
