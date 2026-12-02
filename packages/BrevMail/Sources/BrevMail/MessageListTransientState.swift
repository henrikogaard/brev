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
import BrevThemes
import Observation
import SwiftUI

/// Isolated `@Observable` container for transient error banners in `MessageListView`
/// so clearing or updating mutation/pagination status avoids invalidating the full list.
@MainActor
@Observable
final class MessageListStatusBannerState {
    private(set) var mutationErrorStatus: MessageListFooterStatus?
    private(set) var loadMoreErrorStatus: MessageListFooterStatus?

    func setMutationError(_ status: MessageListFooterStatus?) {
        guard mutationErrorStatus != status else { return }
        mutationErrorStatus = status
    }

    func clearMutationError() {
        setMutationError(nil)
    }

    func setLoadMoreError(_ status: MessageListFooterStatus?) {
        guard loadMoreErrorStatus != status else { return }
        loadMoreErrorStatus = status
    }

    func clearLoadMoreError() {
        setLoadMoreError(nil)
    }
}

/// Isolated `@Observable` container for transient confirmation dialogs, alerts,
/// and sheets presented from `MessageListView` so presenting or dismissing an
/// action confirmation never re-diffs the entire message list.
@MainActor
@Observable
final class MessageListDialogState {
    var swipeMoreHeader: MessageHeader?
    var pendingDeleteHeaderID: MessageHeader.ID?
    var isBulkPermanentDeletePresented = false
    var pendingBlockSenderHeader: MessageHeader?
    var pendingSnoozeHeaders: [MessageHeader] = []

    func clearSwipeMore() {
        guard swipeMoreHeader != nil else { return }
        swipeMoreHeader = nil
    }

    func clearPendingDelete() {
        guard pendingDeleteHeaderID != nil else { return }
        pendingDeleteHeaderID = nil
    }

    func clearPendingBlockSender() {
        guard pendingBlockSenderHeader != nil else { return }
        pendingBlockSenderHeader = nil
    }

    func clearPendingSnooze() {
        guard !pendingSnoozeHeaders.isEmpty else { return }
        pendingSnoozeHeaders = []
    }
}

/// Unobserved reference box holding non-visual task handles, monotonic request
/// counters, and People/Updates scan bookkeeping so row clicks and debounced
/// background work never trigger `@State` invalidations on `MessageListView`.
final class MessageListWorkStateBox {
    var refreshArrivalClearTask: Task<Void, Never>?
    var threadCountsRebuildTask: Task<Void, Never>?
    var workflowSnoozeLookupTask: Task<Void, Never>?
    var workflowSnoozeRequestGeneration = 0
    var nextMutationRequestID = 0
    var peopleUpdatesScannedScopeKey = ""
    var peopleUpdatesScannedMessageIDs: Set<MessageHeader.ID> = []

    deinit {
        refreshArrivalClearTask?.cancel()
        threadCountsRebuildTask?.cancel()
        workflowSnoozeLookupTask?.cancel()
    }
}

/// Inline mutation-error banner isolated in its own child `View` so clearing or
/// surfacing a mutation error never re-evaluates `MessageListView.body`.
struct MessageListMutationErrorBanner: View {
    let statusState: MessageListStatusBannerState
    let onRetry: () -> Void

    var body: some View {
        if let status = statusState.mutationErrorStatus {
            BrevInlineStatus(
                message: status.message,
                tone: .danger,
                actionTitle: status.actionTitle,
                onAction: onRetry,
                onDismiss: {
                    statusState.clearMutationError()
                }
            )
        }
    }
}

/// Background host view owning transient confirmation dialogs, alerts, and the
/// snooze-picker sheet for `MessageListView` so dialog state changes only
/// re-evaluate this lightweight transparent host rather than the message list.
struct MessageListDialogsHost<SwipeMoreContent: View>: View {
    @Environment(\.brevTheme) private var theme
    let dialogState: MessageListDialogState
    let allFolders: [Folder]
    let workflowSourceID: MailSourceID?
    let resolveHeader: (MessageHeader.ID) -> MessageHeader?
    let isPermanentDelete: (MessageHeader) -> Bool
    let bulkSelectionCount: () -> Int
    let onConfirmDelete: () -> Void
    let onConfirmBulkPermanentDelete: () -> Void
    let onConfirmBlockSender: () -> Void
    let onConfirmSnooze: (Date) -> Void
    @ViewBuilder let swipeMoreActions: (MessageHeader) -> SwipeMoreContent

    var body: some View {
        Color.clear
            .confirmationDialog(
                dialogState.swipeMoreHeader?.subject ?? "",
                isPresented: isSwipeMorePresented,
                titleVisibility: .visible,
                presenting: dialogState.swipeMoreHeader
            ) { header in
                swipeMoreActions(header)
            }
            .alert(String(localized: "Delete Message?", bundle: .module), isPresented: isDeleteMessageAlertPresented) {
                Button(String(localized: "Delete", bundle: .module), role: .destructive) {
                    onConfirmDelete()
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                    dialogState.clearPendingDelete()
                }
            } message: {
                if let id = dialogState.pendingDeleteHeaderID, let header = resolveHeader(id) {
                    if isPermanentDelete(header) {
                        Text(MailUndoableDelete.permanentDeleteMessage(count: 1, folders: allFolders))
                    } else {
                        Text("Delete \"\(header.subject)\"?", bundle: .module)
                    }
                } else {
                    Text("Delete this message?", bundle: .module)
                }
            }
            .alert(
                String(localized: "Permanently Delete?", bundle: .module),
                isPresented: isBulkPermanentDeletePresented
            ) {
                Button(String(localized: "Delete", bundle: .module), role: .destructive) {
                    onConfirmBulkPermanentDelete()
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: {
                Text(MailUndoableDelete.permanentDeleteMessage(
                    count: bulkSelectionCount(),
                    folders: allFolders
                ))
            }
            .alert(String(localized: "Block Sender?", bundle: .module), isPresented: isBlockSenderAlertPresented) {
                Button(String(localized: "Block", bundle: .module), role: .destructive) {
                    onConfirmBlockSender()
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                    dialogState.clearPendingBlockSender()
                }
            } message: {
                if let header = dialogState.pendingBlockSenderHeader {
                    Text(
                        "Block \"\(header.from.email)\"? Future messages from this address will be marked as junk.",
                        bundle: .module
                    )
                } else {
                    Text("Block this sender?", bundle: .module)
                }
            }
            .sheet(isPresented: isSnoozePickerPresented) {
                if let header = dialogState.pendingSnoozeHeaders.first {
                    SnoozePickerView(
                        header: header,
                        sourceID: workflowSourceID,
                        onConfirm: onConfirmSnooze,
                        onCancel: {
                            dialogState.clearPendingSnooze()
                        }
                    )
                    .brevSheetAppearance(theme)
                }
            }
    }

    private var isSwipeMorePresented: Binding<Bool> {
        Binding(
            get: { dialogState.swipeMoreHeader != nil },
            set: { isPresented in
                if !isPresented { dialogState.clearSwipeMore() }
            }
        )
    }

    private var isDeleteMessageAlertPresented: Binding<Bool> {
        Binding(
            get: { dialogState.pendingDeleteHeaderID != nil },
            set: { isPresented in
                if !isPresented { dialogState.clearPendingDelete() }
            }
        )
    }

    private var isBulkPermanentDeletePresented: Binding<Bool> {
        Binding(
            get: { dialogState.isBulkPermanentDeletePresented },
            set: { dialogState.isBulkPermanentDeletePresented = $0 }
        )
    }

    private var isBlockSenderAlertPresented: Binding<Bool> {
        Binding(
            get: { dialogState.pendingBlockSenderHeader != nil },
            set: { isPresented in
                if !isPresented { dialogState.clearPendingBlockSender() }
            }
        )
    }

    private var isSnoozePickerPresented: Binding<Bool> {
        Binding(
            get: { !dialogState.pendingSnoozeHeaders.isEmpty },
            set: { isPresented in
                if !isPresented { dialogState.clearPendingSnooze() }
            }
        )
    }
}
