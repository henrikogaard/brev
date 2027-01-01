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
    private(set) var accountName: String?
    private(set) var placesRetryInSidebar = false

    func setPresentationContext(accountName: String?, placesRetryInSidebar: Bool) {
        if self.accountName != accountName {
            self.accountName = accountName
        }
        if self.placesRetryInSidebar != placesRetryInSidebar {
            self.placesRetryInSidebar = placesRetryInSidebar
        }
    }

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

/// Stable reference holder for top status-rail callbacks.
///
/// Kept as a single per-window object in `@Environment` (like `ReaderAskAIAction`)
/// rather than passing rebuilt closures into `MailRootTopChromeStatusRail`.
/// Before SwiftUI finishes preparing type metadata on `.utility`, raw-byte view
/// comparison treats rebuilt closures on an `@Environment`-reading child inside
/// `.safeAreaInset(edge: .top)` as changed on every layout pass, spinning the
/// compact `NavigationStack` main thread at launch.
@MainActor
final class MailRootStatusBannerActions {
    private var retryRootStatusHandler: (@MainActor () -> Void)?
    private var dismissRootStatusHandler: (@MainActor () -> Void)?
    private var retryOfflineHandler: (@MainActor () -> Void)?
    private var reviewHeldSendsHandler: (@MainActor () -> Void)?
    private var importBannerActionHandler: (@MainActor (ImportProgressBannerAction) -> Void)?

    func update(
        onRetryRootStatus: @escaping @MainActor () -> Void,
        onDismissRootStatus: @escaping @MainActor () -> Void,
        onRetryOffline: @escaping @MainActor () -> Void,
        onReviewHeldSends: @escaping @MainActor () -> Void,
        onImportBannerAction: @escaping @MainActor (ImportProgressBannerAction) -> Void
    ) {
        retryRootStatusHandler = onRetryRootStatus
        dismissRootStatusHandler = onDismissRootStatus
        retryOfflineHandler = onRetryOffline
        reviewHeldSendsHandler = onReviewHeldSends
        importBannerActionHandler = onImportBannerAction
    }

    func retryRootStatus() {
        retryRootStatusHandler?()
    }

    func dismissRootStatus() {
        dismissRootStatusHandler?()
    }

    func retryOffline() {
        retryOfflineHandler?()
    }

    func reviewHeldSends() {
        reviewHeldSendsHandler?()
    }

    func performImportBannerAction(_ action: ImportProgressBannerAction) {
        importBannerActionHandler?(action)
    }
}

private struct MailRootStatusBannerActionsKey: EnvironmentKey {
    static let defaultValue: MailRootStatusBannerActions? = nil
}

extension EnvironmentValues {
    var mailRootStatusBannerActions: MailRootStatusBannerActions? {
        get { self[MailRootStatusBannerActionsKey.self] }
        set { self[MailRootStatusBannerActionsKey.self] = newValue }
    }
}

private struct MailRootStatusBannerActionsModifier: ViewModifier {
    let onRetryRootStatus: @MainActor () -> Void
    let onDismissRootStatus: @MainActor () -> Void
    let onRetryOffline: @MainActor () -> Void
    let onReviewHeldSends: @MainActor () -> Void
    let onImportBannerAction: @MainActor (ImportProgressBannerAction) -> Void
    @State private var actions = MailRootStatusBannerActions()

    func body(content: Content) -> some View {
        actions.update(
            onRetryRootStatus: onRetryRootStatus,
            onDismissRootStatus: onDismissRootStatus,
            onRetryOffline: onRetryOffline,
            onReviewHeldSends: onReviewHeldSends,
            onImportBannerAction: onImportBannerAction
        )
        return content.environment(\.mailRootStatusBannerActions, actions)
    }
}

extension View {
    func mailRootStatusBannerActions(
        onRetryRootStatus: @escaping @MainActor () -> Void,
        onDismissRootStatus: @escaping @MainActor () -> Void,
        onRetryOffline: @escaping @MainActor () -> Void,
        onReviewHeldSends: @escaping @MainActor () -> Void,
        onImportBannerAction: @escaping @MainActor (ImportProgressBannerAction) -> Void
    ) -> some View {
        modifier(MailRootStatusBannerActionsModifier(
            onRetryRootStatus: onRetryRootStatus,
            onDismissRootStatus: onDismissRootStatus,
            onRetryOffline: onRetryOffline,
            onReviewHeldSends: onReviewHeldSends,
            onImportBannerAction: onImportBannerAction
        ))
    }
}

/// Top chrome status rail isolated in its own child `View` so changes to
/// `syncProgress`, `importSyncHealth`, `rootStatus`, or `monitor.isOnline`
/// re-evaluate only this banner strip rather than `BrevMailRootView`.
struct MailRootTopChromeStatusRail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mailRootStatusBannerActions) private var actions
    let statusBannerState: MailRootStatusBannerState
    let monitor: NetworkReachabilityMonitor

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
        if let chrome = MailRootChromeStatusPolicy.resolve(
            rootStatus: statusBannerState.rootStatus,
            isOnline: monitor.isOnline,
            importHealth: statusBannerState.importSyncHealth,
            folderSyncProgress: statusBannerState.syncProgress,
            heldSends: statusBannerState.heldSends
        ) {
            // iPhone and iPad show a notice, so it doesn't read as part of the
            // navigation bar above it. The Mac has a band across the window.
            #if os(iOS)
            strip(chrome)
                .brevInlineStatusPlacement(.form)
                .padding(.horizontal, BrevSpacing.sm)
                .padding(.vertical, BrevSpacing.xxs)
            #else
            strip(chrome)
            #endif
        }
    }

    @ViewBuilder
    private func strip(_ chrome: MailRootTopChrome) -> some View {
        switch chrome {
        case .rootStatus(let status):
            BrevInlineStatus(
                message: status.message,
                tone: status.tone.inlineStatusTone,
                actionTitle: status.actionTitle,
                onAction: { actions?.retryRootStatus() },
                onDismiss: { actions?.dismissRootStatus() }
            )
        case .offline:
            BrevInlineStatus(
                message: String(localized: "You're offline. Brev sends your changes later.", bundle: .module),
                tone: .warning,
                actionTitle: String(localized: "Try Again", bundle: .module),
                onAction: { actions?.retryOffline() }
            )
        case .heldSends(let notice):
            BrevInlineStatus(
                message: notice.message,
                tone: .warning,
                actionTitle: String(localized: "Open Outbox", bundle: .module),
                onAction: { actions?.reviewHeldSends() },
                onDismiss: { statusBannerState.acknowledgeHeldSends() }
            )
        case .importProgress(let notice) where notice.action == .retry && statusBannerState.retryAvailableAt != nil:
            if !statusBannerState.placesRetryInSidebar, let until = statusBannerState.retryAvailableAt {
                MailSyncPauseLabel(until: until, reason: notice.message, accountName: statusBannerState.accountName)
                    .padding(.horizontal, BrevSpacing.md)
                    .padding(.vertical, BrevSpacing.xs)
            }
        #if os(macOS)
        case .importProgress(let notice) where notice.action == .retry:
            if !statusBannerState.placesRetryInSidebar {
                MailSyncRetryNotice(notice: notice, accountName: statusBannerState.accountName) {
                    actions?.performImportBannerAction(.retry)
                }
                .padding(.horizontal, BrevSpacing.md)
                .padding(.vertical, BrevSpacing.xs)
            }
        #endif
        case .importProgress(let presentation):
            ImportProgressBanner(
                presentation: presentation,
                onAction: presentation.action.map { action in
                    { actions?.performImportBannerAction(action) }
                }
            )
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// Why the provider has stopped Brev, and when it goes on: the actual deadline, with the day for a longer pause.
struct MailSyncPauseLabel: View {
    @Environment(\.locale) private var locale
    @Environment(\.brevTheme) private var theme
    let until: Date
    var reason: String?
    let accountName: String?

    var body: some View {
        let deadline = until.formatted(Date.FormatStyle(
            date: Calendar.current.isDateInToday(until) ? .omitted : .abbreviated,
            time: .shortened, locale: locale
        ))
        let title = String(localized: LocalizedStringResource(
            "Next try: \(deadline)", locale: locale, bundle: .atURL(Bundle.module.bundleURL)
        ))
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            if let reason {
                Text(verbatim: reason)
                    .textSelection(.enabled)
            }
            Label(title, systemImage: "clock")
                .accessibilityHint(Text(accountName ?? ""))
        }
        .brevFont(.caption)
        .foregroundStyle(theme.textSecondary.color)
        .fixedSize(horizontal: false, vertical: true)
        .help([accountName, title].compactMap { $0 }.joined(separator: " — "))
    }
}

#if os(macOS)
/// What is wrong with the account and why, with a way to try again. A click shows a long reason in full.
struct MailSyncRetryNotice: View {
    let notice: ImportProgressBannerPresentation
    let accountName: String?
    let onRetry: () -> Void
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Button {
                showsDetails.toggle()
            } label: {
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    HStack(spacing: BrevSpacing.xs) {
                        BrevStatusSymbol(.warning)
                        Text(verbatim: notice.title)
                    }
                    if let message = notice.message {
                        Text(verbatim: message)
                            .lineLimit(4)
                    }
                }
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
            }
            .brevPlainButtonStyle()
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
                String(localized: LocalizedStringResource("Try Again", locale: locale, bundle: .atURL(Bundle.module.bundleURL))),
                action: onRetry
            )
            .buttonStyle(.borderless)
            .foregroundStyle(theme.accent.color)
            .fixedSize()
        }
        .brevFont(.caption)
    }
}
#endif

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

extension View {
    /// Shows the workspace toast below the content of a sheet, which covers the
    /// workspace's own. It takes its own space, so it never lies over the message field.
    func mailSheetToast(@ViewBuilder _ toast: () -> some View) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0, content: toast)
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
