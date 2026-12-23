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
import BrevDesign
import BrevSettings
import BrevThemes
import Observation
import SwiftUI

/// Isolated `@Observable` container for high-churn top chrome banner state
/// (`rootStatus`, `importSyncHealth`, `syncProgress`) so sync ticks and transient
/// banner updates only re-evaluate `MailRootTopChromeStatusRail`, never the full
/// `BrevMailRootView` 3-pane split hierarchy.
@MainActor
@Observable
final class MailRootStatusBannerState {
    private(set) var rootStatus: MailRootStatus?
    private(set) var importSyncHealth: AccountSyncHealth?
    private(set) var retryAvailableAt: Date?
    private(set) var syncProgress: MailSyncProgress?
    private(set) var heldSends: HeldScheduledSendNotice?

    func setRootStatus(_ status: MailRootStatus?) {
        guard rootStatus != status else { return }
        rootStatus = status
    }

    func clearRootStatus() {
        setRootStatus(nil)
    }

    func setHeldSends(_ notice: HeldScheduledSendNotice?) {
        guard heldSends != notice else { return }
        heldSends = notice
    }

    /// Records that the user has seen the notice, so it does not return for the same messages.
    func acknowledgeHeldSends() {
        heldSends?.acknowledge()
        setHeldSends(nil)
    }

    func setImportSyncHealth(_ health: AccountSyncHealth?, retryAt: Date? = nil) {
        if retryAvailableAt != retryAt { retryAvailableAt = retryAt }
        if importSyncHealth != health { importSyncHealth = health }
    }

    func setSyncProgress(_ progress: MailSyncProgress?) {
        guard syncProgress != progress else { return }
        syncProgress = progress
    }

    func updateSyncProgress(completed: Int, total: Int) {
        if total > 0, completed < total {
            setSyncProgress(MailSyncProgress(completed: completed, total: total))
        } else {
            setSyncProgress(nil)
        }
    }

    func clearSyncProgress() {
        setSyncProgress(nil)
    }
}

/// Isolated `@Observable` container for short-lived bottom toast presentation
/// and auto-dismiss scheduling so toast transitions never invalidate `BrevMailRootView`.
@MainActor
@Observable
final class MailRootToastState {
    nonisolated static let defaultDismissDelay: Duration = .milliseconds(2500)
    /// Time to read a warning that asks the user to do something.
    nonisolated static let warningDismissDelay: Duration = .seconds(8)

    private(set) var ephemeralToast: MailRootEphemeralToast?

    @ObservationIgnored private let dismissDelay: Duration
    @ObservationIgnored private let dismissTaskBox = TaskBox()

    init(dismissDelay: Duration = defaultDismissDelay) {
        self.dismissDelay = dismissDelay
    }

    /// - Parameter delay: How long the toast stays; `nil` uses the default.
    func show(_ toast: MailRootEphemeralToast, for delay: Duration? = nil) {
        dismissTaskBox.cancel()
        ephemeralToast = toast
        let toastID = toast.id
        let delay = delay ?? dismissDelay
        dismissTaskBox.replace(with: Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self, ephemeralToast?.id == toastID else { return }
            ephemeralToast = nil
        })
    }

    func dismiss() {
        dismissTaskBox.cancel()
        guard ephemeralToast != nil else { return }
        ephemeralToast = nil
    }

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?

        func replace(with newTask: Task<Void, Never>) {
            let previous = lock.withLock { () -> Task<Void, Never>? in
                let old = task
                task = newTask
                return old
            }
            previous?.cancel()
        }

        func cancel() {
            let previous = lock.withLock { () -> Task<Void, Never>? in
                let old = task
                task = nil
                return old
            }
            previous?.cancel()
        }

        deinit {
            task?.cancel()
        }
    }
}

/// Unobserved reference box holding high-frequency root watchdog heartbeat ticks
/// and import-health polling task handles so backend events never trigger SwiftUI
/// `@State` invalidations on `BrevMailRootView`.
final class MailRootWatchdogStateBox {
    var rootWorkProgressTick = 0
    var importSyncHealthPollingTask: Task<Void, Never>?

    func bumpProgress() {
        rootWorkProgressTick &+= 1
    }

    func cancelImportSyncHealthPolling() {
        importSyncHealthPollingTask?.cancel()
        importSyncHealthPollingTask = nil
    }

    deinit {
        importSyncHealthPollingTask?.cancel()
    }
}

/// Top chrome status rail isolated in its own child `View` so changes to
/// `syncProgress`, `importSyncHealth`, `rootStatus`, or `monitor.isOnline`
/// re-evaluate only this banner strip rather than `BrevMailRootView`.
struct MailRootTopChromeStatusRail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var accountName: String?
    var placesRetryInSidebar = false
    let statusBannerState: MailRootStatusBannerState
    let monitor: NetworkReachabilityMonitor
    let onRetryRootStatus: () -> Void
    let onDismissRootStatus: () -> Void
    let onRetryOffline: () -> Void
    let onReviewHeldSends: () -> Void
    let onImportBannerAction: (ImportProgressBannerAction) -> Void

    var body: some View {
        railContent
            .animation(reduceMotion ? nil : .default, value: statusBannerState.importSyncHealth)
            .animation(reduceMotion ? nil : .default, value: statusBannerState.syncProgress)
            .animation(reduceMotion ? nil : .default, value: statusBannerState.rootStatus)
            .animation(reduceMotion ? nil : .default, value: statusBannerState.heldSends)
            .animation(reduceMotion ? nil : .default, value: monitor.isOnline)
    }

    @ViewBuilder
    private var railContent: some View {
        let chrome = MailRootChromeStatusPolicy.resolve(
            rootStatus: statusBannerState.rootStatus,
            isOnline: monitor.isOnline,
            importHealth: statusBannerState.importSyncHealth,
            folderSyncProgress: statusBannerState.syncProgress,
            heldSends: statusBannerState.heldSends
        )
        // iOS presents the rail as an inset card so the banner doesn't read
        // as part of the navigation bar it sits directly beneath; macOS keeps
        // the full-width band inside the workspace chrome.
        #if os(iOS)
        let isInsetBanner = true
        #else
        let isInsetBanner = false
        #endif
        switch chrome {
        case .rootStatus(let status):
            BrevInlineStatus(
                message: status.message,
                tone: status.tone.inlineStatusTone,
                actionTitle: status.actionTitle,
                onAction: onRetryRootStatus,
                onDismiss: onDismissRootStatus,
                inset: isInsetBanner
            )
        case .offline:
            BrevInlineStatus(
                message: String(localized: "You're offline. Changes are queued.", bundle: .module),
                tone: .warning,
                actionTitle: String(localized: "Retry", bundle: .module),
                onAction: onRetryOffline,
                onDismiss: nil,
                inset: isInsetBanner
            )
        case .heldSends(let notice):
            BrevInlineStatus(
                message: notice.message,
                tone: .warning,
                actionTitle: String(localized: "Open Outbox", bundle: .module),
                onAction: onReviewHeldSends,
                onDismiss: { statusBannerState.acknowledgeHeldSends() },
                inset: isInsetBanner
            )
        case .importProgress(let notice) where notice.action == .retry && statusBannerState.retryAvailableAt != nil:
            if !placesRetryInSidebar, let until = statusBannerState.retryAvailableAt {
                MailSyncPauseLabel(until: until, accountName: accountName)
                    .padding(.horizontal, BrevSpacing.md)
                    .padding(.vertical, BrevSpacing.xs)
            }
        case .importProgress(let notice) where !isInsetBanner && notice.action == .retry:
            if !placesRetryInSidebar {
                MailSyncRetryNotice(notice: notice, accountName: accountName) { onImportBannerAction(.retry) }
                    .padding(.horizontal, BrevSpacing.md)
                    .padding(.vertical, BrevSpacing.xs)
            }
        case .importProgress(let presentation):
            ImportProgressBanner(
                presentation: presentation,
                onAction: presentation.action.map { action in
                    { onImportBannerAction(action) }
                },
                inset: isInsetBanner
            )
            .transition(.move(edge: .top).combined(with: .opacity))
        case nil:
            EmptyView()
        }
    }
}

/// Use the actual provider deadline, including the day for a longer pause.
struct MailSyncPauseLabel: View {
    @Environment(\.locale) private var locale
    @Environment(\.brevTheme) private var theme
    let until: Date
    let accountName: String?

    var body: some View {
        let deadline = until.formatted(Date.FormatStyle(
            date: Calendar.current.isDateInToday(until) ? .omitted : .abbreviated,
            time: .shortened, locale: locale
        ))
        let title = String(localized: LocalizedStringResource(
            "Retry after \(deadline)", locale: locale, bundle: .atURL(Bundle.module.bundleURL)
        ))
        Label(title, systemImage: "clock")
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHint(Text(accountName ?? ""))
            .help([accountName, title].compactMap { $0 }.joined(separator: " — "))
    }
}

/// A compact account status with a separate retry target and inspectable provider details.
struct MailSyncRetryNotice: View {
    let notice: ImportProgressBannerPresentation
    let accountName: String?
    let onRetry: () -> Void
    @Environment(\.locale) private var locale
    @State private var showsDetails = false

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            Button {
                showsDetails.toggle()
            } label: {
                Label(notice.title, systemImage: "exclamationmark.triangle")
                    .lineLimit(1)
            }
            .popover(isPresented: $showsDetails) {
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    Text(accountName ?? notice.title).brevFont(.headline)
                    if let message = notice.message {
                        Text(message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding()
                .frame(minWidth: 240, idealWidth: 280, maxWidth: 360)
            }
            Button(
                String(localized: LocalizedStringResource("Retry", locale: locale, bundle: .atURL(Bundle.module.bundleURL))),
                action: onRetry
            )
            .fixedSize()
            .layoutPriority(1)
        }
        .buttonStyle(.borderless)
        .brevFont(.caption)
    }
}

/// Bottom undo / ephemeral toast overlay isolated in its own child `View` so
/// toast appearance, countdowns, and dismissal never re-evaluate `BrevMailRootView`.
struct MailRootToastOverlay: View {
    let undoQueue: UndoQueue
    let toastState: MailRootToastState
    let isCommandBlocked: Bool
    let bottomPadding: CGFloat
    let onUndo: () -> Void
    let onRetry: () -> Void

    var body: some View {
        if undoQueue.isUndoing || undoQueue.errorMessage != nil || undoQueue.current != nil {
            MailUndoToast(
                queue: undoQueue,
                isBlocked: isCommandBlocked || undoQueue.isMutationInFlight,
                onUndo: onUndo,
                onRetry: onRetry
            )
            .padding(.horizontal, BrevSpacing.lg)
            .padding(.bottom, bottomPadding)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let ephemeralToast = toastState.ephemeralToast {
            BrevToast(
                message: ephemeralToast.message,
                tone: ephemeralToast.tone.inlineStatusTone,
                onDismiss: { toastState.dismiss() }
            )
            .padding(.horizontal, BrevSpacing.lg)
            .padding(.bottom, bottomPadding)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .animation(.easeInOut(duration: 0.2), value: ephemeralToast.id)
        }
    }
}

/// Folder-export progress inset isolated in its own child `View` so per-message
/// export progress updates never re-evaluate `BrevMailRootView`.
struct MailRootFolderExportInset: View {
    let controller: MailFolderExportController

    var body: some View {
        if controller.state != .idle {
            MailFolderExportStatusView(
                state: controller.state,
                sourceTitle: controller.sourceTitle,
                onCancel: { controller.cancel() },
                onDismiss: { controller.dismiss() }
            )
            .frame(maxWidth: 640)
            .padding(BrevSpacing.sm)
            .frame(maxWidth: .infinity)
        }
    }
}
