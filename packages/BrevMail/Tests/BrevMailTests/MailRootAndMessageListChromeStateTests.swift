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
@testable import BrevMail
import Foundation
import Observation
import Testing

@Suite("MailRoot and MessageList volatile chrome state isolation")
@MainActor
struct MailRootAndMessageListChromeStateTests {
    @Test("MailRootStatusBannerState updates, deduplicates equal writes, and isolates fields")
    func mailRootStatusBannerStateIsolationAndDeduplication() {
        let state = MailRootStatusBannerState()
        let status = MailRootStatus(message: "Refresh failed", tone: .warning, actionTitle: "Try Again")

        state.setRootStatus(status)
        #expect(state.rootStatus == status)

        // Writing an identical status does not trigger an Observation invalidation.
        let duplicateNotified = ObservationFlag()
        withObservationTracking {
            _ = state.rootStatus
        } onChange: {
            duplicateNotified.markFired()
        }
        state.setRootStatus(status)
        #expect(duplicateNotified.fired == false)

        // Updating syncProgress does not invalidate observers that only read rootStatus.
        let rootStatusNotifiedOnSyncTick = ObservationFlag()
        withObservationTracking {
            _ = state.rootStatus
        } onChange: {
            rootStatusNotifiedOnSyncTick.markFired()
        }
        state.updateSyncProgress(completed: 2, total: 10)
        #expect(state.syncProgress == MailSyncProgress(completed: 2, total: 10))
        #expect(rootStatusNotifiedOnSyncTick.fired == false)

        // Completing sync clears syncProgress cleanly.
        state.updateSyncProgress(completed: 10, total: 10)
        #expect(state.syncProgress == nil)
        state.updateSyncProgress(completed: 0, total: 0)
        #expect(state.syncProgress == nil)

        state.clearRootStatus()
        #expect(state.rootStatus == nil)
    }

    @Test("MailRootToastState shows, replaces without stale auto-dismiss, and auto-dismisses")
    func mailRootToastStateShowReplaceAndAutoDismiss() async {
        let toastState = MailRootToastState(dismissDelay: .milliseconds(50))
        let first = MailRootEphemeralToast(message: "Moved to Archive", tone: .success)
        toastState.show(first)
        #expect(toastState.ephemeralToast == first)

        // Replace before the first toast expires: the first timer must be cancelled.
        try? await Task.sleep(for: .milliseconds(25))
        let second = MailRootEphemeralToast(message: "Moved to Projects", tone: .success)
        toastState.show(second)
        #expect(toastState.ephemeralToast == second)

        // Past the first toast's original expiry (~50ms), the replacement is still visible.
        try? await Task.sleep(for: .milliseconds(30))
        #expect(toastState.ephemeralToast == second)

        // After the replacement's own delay finishes, it auto-dismisses.
        try? await Task.sleep(for: .milliseconds(50))
        #expect(toastState.ephemeralToast == nil)
    }

    @Test("MailRootToastState manual dismiss cancels pending timer and skips redundant nil notifications")
    func mailRootToastStateManualDismiss() async {
        let toastState = MailRootToastState(dismissDelay: .milliseconds(80))
        let toast = MailRootEphemeralToast(message: "Saved draft", tone: .info)
        toastState.show(toast)
        #expect(toastState.ephemeralToast == toast)

        toastState.dismiss()
        #expect(toastState.ephemeralToast == nil)

        let redundantDismissNotified = ObservationFlag()
        withObservationTracking {
            _ = toastState.ephemeralToast
        } onChange: {
            redundantDismissNotified.markFired()
        }
        toastState.dismiss()
        #expect(redundantDismissNotified.fired == false)

        try? await Task.sleep(for: .milliseconds(100))
        #expect(toastState.ephemeralToast == nil)
    }

    @Test("MessageListStatusBannerState deduplicates nil clears and isolates mutation vs pagination errors")
    func messageListStatusBannerStateIsolation() {
        let state = MessageListStatusBannerState()

        // Clearing an already-nil banner emits zero Observation notifications.
        let nilClearNotified = ObservationFlag()
        withObservationTracking {
            _ = state.mutationErrorStatus
            _ = state.loadMoreErrorStatus
        } onChange: {
            nilClearNotified.markFired()
        }
        state.clearMutationError()
        state.clearLoadMoreError()
        #expect(nilClearNotified.fired == false)

        let mutationError = MessageListFooterStatus(message: "Couldn't archive message", actionTitle: "Try Again")
        let loadMoreNotified = ObservationFlag()
        withObservationTracking {
            _ = state.loadMoreErrorStatus
        } onChange: {
            loadMoreNotified.markFired()
        }
        state.setMutationError(mutationError)
        #expect(state.mutationErrorStatus == mutationError)
        #expect(loadMoreNotified.fired == false)

        let pageError = MessageListFooterStatus(message: "Couldn't load older messages", actionTitle: "Try Again")
        state.setLoadMoreError(pageError)
        #expect(state.loadMoreErrorStatus == pageError)

        state.clearMutationError()
        state.clearLoadMoreError()
        #expect(state.mutationErrorStatus == nil)
        #expect(state.loadMoreErrorStatus == nil)
    }

    @Test("MessageListDialogState tracks and isolates transient alerts, sheets, and confirmation dialogs")
    func messageListDialogStateTransitionsAndIsolation() {
        let state = MessageListDialogState()
        let header = MessageHeader(
            id: "msg-dialog-1",
            threadID: "thread-1",
            folderID: "INBOX",
            from: Correspondent(email: "sender@example.test"),
            to: [Correspondent(email: "user@example.test")],
            subject: "Quarterly report",
            snippet: "Attached",
            date: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let deleteObserverFired = ObservationFlag()
        withObservationTracking {
            _ = state.pendingDeleteHeaderID
        } onChange: {
            deleteObserverFired.markFired()
        }
        state.swipeMoreHeader = header
        #expect(state.swipeMoreHeader == header)
        #expect(deleteObserverFired.fired == false)

        state.clearSwipeMore()
        #expect(state.swipeMoreHeader == nil)

        state.pendingDeleteHeaderID = header.id
        #expect(state.pendingDeleteHeaderID == header.id)
        state.clearPendingDelete()
        #expect(state.pendingDeleteHeaderID == nil)

        state.isBulkPermanentDeletePresented = true
        #expect(state.isBulkPermanentDeletePresented == true)
        state.isBulkPermanentDeletePresented = false
        #expect(state.isBulkPermanentDeletePresented == false)

        state.pendingBlockSenderHeader = header
        #expect(state.pendingBlockSenderHeader == header)
        state.clearPendingBlockSender()
        #expect(state.pendingBlockSenderHeader == nil)

        state.pendingSnoozeHeaders = [header]
        #expect(state.pendingSnoozeHeaders == [header])
        state.clearPendingSnooze()
        #expect(state.pendingSnoozeHeaders.isEmpty)
    }
}

private final class ObservationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = false

    var fired: Bool {
        lock.withLock { storage }
    }

    func markFired() {
        lock.withLock { storage = true }
    }
}
