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
    /// The message a new label will be applied to once created.
    var pendingNewLabelHeader: MessageHeader?
    var newLabelName = ""

    func presentNewLabel(for header: MessageHeader) {
        newLabelName = ""
        pendingNewLabelHeader = header
    }

    func clearPendingNewLabel() {
        guard pendingNewLabelHeader != nil else { return }
        pendingNewLabelHeader = nil
        newLabelName = ""
    }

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
    var workflowSnoozeLookupTask: Task<Void, Never>?
    var workflowSnoozeRequestGeneration = 0
    var nextMutationRequestID = 0
    var peopleUpdatesScannedScopeKey = ""
    var peopleUpdatesScannedMessageIDs: Set<MessageHeader.ID> = []

    deinit {
        refreshArrivalClearTask?.cancel()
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

/// The list behind a row's "More" swipe button. It belongs to the row, because the
/// system points the list at the view that presents it. It reads the presented row in
/// its own body, so opening the list never redraws the rows.
struct MessageRowMoreDialog<Actions: View>: View {
    let subject: String
    /// Whether this row's list is open. Set to false when it closes.
    let isPresented: Binding<Bool>
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        Color.clear
            .confirmationDialog(subject, isPresented: isPresented, titleVisibility: .visible, actions: actions)
            // A row that leaves the list must not reopen its actions when it returns.
            .onDisappear {
                if isPresented.wrappedValue { isPresented.wrappedValue = false }
            }
    }
}

/// Background host view owning transient confirmation dialogs, alerts, and the
/// snooze-picker sheet for `MessageListView` so dialog state changes only
/// re-evaluate this lightweight transparent host rather than the message list.
struct MessageListDialogsHost: View {
    @Environment(\.brevTheme) private var theme
    let dialogState: MessageListDialogState
    let allFolders: [Folder]
    let workflowSourceID: MailSourceID?
    let resolveHeader: (MessageHeader.ID) -> MessageHeader?
    let isPermanentDelete: (MessageHeader) -> Bool
    let bulkDeleteConfirmation: () -> MailDeleteConfirmation
    let onConfirmDelete: (MessageHeader) -> Void
    let onConfirmBulkPermanentDelete: () -> Void
    /// Receives the header the alert presented; dismissal clears dialog state first.
    let onConfirmBlockSender: (MessageHeader) -> Void
    let onConfirmSnooze: (Date) -> Void
    let onConfirmNewLabel: (MessageHeader, String) -> Void

    var body: some View {
        Color.clear
            .alert(String(localized: "Delete Message?", bundle: .module), isPresented: isDeleteMessageAlertPresented,
                   presenting: dialogState.pendingDeleteHeaderID.flatMap(resolveHeader)) { header in
                Button(String(localized: "Delete", bundle: .module), role: .destructive) {
                    onConfirmDelete(header)
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                    dialogState.clearPendingDelete()
                }
            } message: { header in
                if isPermanentDelete(header) {
                    Text(MailDeleteConfirmation(headers: [header], folders: allFolders).message)
                } else {
                    Text("Delete \"\(header.subject)\"?", bundle: .module)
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
                Text(bulkDeleteConfirmation().message)
            }
            .alert(
                String(localized: "Block Sender?", bundle: .module),
                isPresented: isBlockSenderAlertPresented,
                presenting: dialogState.pendingBlockSenderHeader
            ) { header in
                Button(String(localized: "Block", bundle: .module), role: .destructive) {
                    onConfirmBlockSender(header)
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                    dialogState.clearPendingBlockSender()
                }
            } message: { header in
                Text(
                    "Block \"\(header.from.email)\"? Future messages from this address won't reach your inbox.",
                    bundle: .module
                )
            }
            .alert(
                String(localized: "newLabel.action", bundle: .module),
                isPresented: isNewLabelAlertPresented,
                presenting: dialogState.pendingNewLabelHeader
            ) { header in
                TextField(String(localized: "Name", bundle: .module), text: newLabelNameBinding)
                Button(String(localized: "Create", bundle: .module)) {
                    // Dismissal clears dialog state before the async action can read it.
                    let name = dialogState.newLabelName
                    dialogState.clearPendingNewLabel()
                    onConfirmNewLabel(header, name)
                }
                .disabled(dialogState.newLabelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                    dialogState.clearPendingNewLabel()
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

    private var isNewLabelAlertPresented: Binding<Bool> {
        Binding(
            get: { dialogState.pendingNewLabelHeader != nil },
            set: { isPresented in
                if !isPresented { dialogState.clearPendingNewLabel() }
            }
        )
    }

    private var newLabelNameBinding: Binding<String> {
        Binding(
            get: { dialogState.newLabelName },
            set: { dialogState.newLabelName = $0 }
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
