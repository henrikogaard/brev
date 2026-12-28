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
import SwiftUI

/// One account's Outbox: scheduled messages and changes that wait for the server.
///
/// Backed by `OutboxManaging` and `ScheduledSendManaging`; a backend without them
/// has an empty Outbox.
public struct OutboxView: View {
    @Environment(\.brevTheme) private var theme
    @State private var mutations: [PendingMutation] = []
    @State private var folders: [Folder] = []
    @State private var isRetrying = false
    @State private var notice: OutboxNotice?
    @State private var scheduled: [PendingScheduledSend] = []
    @State private var changingSchedule: PendingScheduledSend?
    /// The message to look for in Sent before it is sent once more.
    @State private var sendingAgain: PendingScheduledSend?
    @State private var contextTransition = ScheduledOutboxContextTransition()
    @State private var loadedContext: ScheduledOutboxContext?
    @State private var loadedGeneration = -1

    private let backend: any MailBackend
    private let sourceID: MailSourceID?
    private let onClose: (() -> Void)?
    private let onScheduledSendCancelled: ((String) -> Void)?

    /// Creates the account's Outbox, filtering source-owned schedules to the effective mailbox.
    /// - Parameters:
    ///   - backend: Backend providing pending mutations and schedules.
    ///   - sourceID: Selected mailbox owner; nil keeps legacy unowned schedules only.
    ///   - onClose: Optional dismissal action for the containing sheet.
    ///   - onScheduledSendCancelled: Optional callback invoked with the draft ID when a scheduled send is cancelled.
    public init(
        backend: any MailBackend,
        sourceID: MailSourceID? = nil,
        onClose: (() -> Void)? = nil,
        onScheduledSendCancelled: ((String) -> Void)? = nil
    ) {
        self.backend = backend
        self.sourceID = sourceID
        self.onClose = onClose
        self.onScheduledSendCancelled = onScheduledSendCancelled
    }

    public var body: some View {
        sheet
            .onChange(of: requestedContext) { _, _ in
                _ = transitionContext(to: requestedContext)
            }
            .task(id: requestedContext) {
                let context = requestedContext
                let generation = transitionContext(to: context)
                await loadMutations(context: context, generation: generation)
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    await loadMutations(context: context, generation: generation)
                }
            }
            .task(id: requestedContext) {
                let context = requestedContext
                folders = []
                let names = await (try? backend.cachedFolders()) ?? []
                if context == requestedContext, !Task.isCancelled { folders = names }
            }
            .sheet(item: $changingSchedule) { entry in
                ScheduleSendSheet(scheduledDate: entry.scheduledFor, unscheduled: .sendsNow) { date in
                    changingSchedule = nil
                    Task { await changeSchedule(entry, to: date ?? Date()) }
                }
                .brevSheetAppearance(theme)
            }
            .alert(String(localized: "Send this message again?", bundle: .module), isPresented: Binding(
                get: { sendingAgain != nil }, set: { if !$0 { sendingAgain = nil } }
            ), presenting: sendingAgain) { entry in
                Button(String(localized: "Choose Time…", bundle: .module)) {
                    sendingAgain = nil
                    changingSchedule = entry
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: { _ in
                Text(
                    "Look in Sent first. If the message is there, sending it again gives everyone a second copy.",
                    bundle: .module
                )
            }
    }

    #if os(macOS)
    private var sheet: some View {
        BrevDialog(
            String(localized: "Outbox", bundle: .module),
            subtitle: backend.account.emailAddress,
            systemImage: "tray.and.arrow.up",
            scrolls: false,
            onClose: { onClose?() },
            content: { content.frame(maxWidth: .infinity, maxHeight: .infinity) }
        )
        .frame(minWidth: 380, idealWidth: 460, minHeight: 360, idealHeight: 480)
    }
    #else
    private var sheet: some View {
        NavigationStack {
            content
                .navigationTitle(String(localized: "Outbox", bundle: .module))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text("Outbox", bundle: .module)
                                .font(.headline)
                                .foregroundStyle(theme.textPrimary.color)
                            Text(verbatim: backend.account.emailAddress)
                                .font(.caption)
                                .foregroundStyle(theme.textSecondary.color)
                                .lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button { onClose?() } label: { Text("Done", bundle: .module) }
                    }
                }
        }
    }
    #endif

    @ViewBuilder
    private var content: some View {
        if isLoadedForCurrentContext {
            OutboxList(
                scheduled: scheduled,
                changes: mutations,
                folders: folders,
                notice: notice,
                isBusy: isRetrying,
                canEditSchedules: backend.extensionService(ScheduledSendEditing.self) != nil,
                onChangeTime: { entry in
                    if entry.state == .needsReview {
                        sendingAgain = entry
                    } else {
                        changingSchedule = entry
                    }
                },
                onMoveToDrafts: { entry in Task { await cancelSchedule(entry) } },
                onDiscard: { change in Task { await discard(change) } },
                onDiscardAll: { Task { await discardAll() } },
                onSync: { Task { await retryAll() } }
            )
            #if os(iOS)
            .refreshable { await loadMutations(context: requestedContext, generation: contextGeneration) }
            #endif
        } else {
            BrevLoadingState(String(localized: "Loading the Outbox…", bundle: .module))
        }
    }

    private var requestedContext: ScheduledOutboxContext {
        ScheduledOutboxContext(backendID: ObjectIdentifier(backend), sourceID: sourceID)
    }

    private var contextGeneration: Int {
        contextTransition.generation
    }

    private func transitionContext(to context: ScheduledOutboxContext) -> Int {
        var transition = contextTransition
        guard transition.transition(to: context) else { return transition.generation }
        contextTransition = transition
        clearLoadedContext()
        return transition.generation
    }

    private var isLoadedForCurrentContext: Bool {
        ScheduledOutboxSourcePolicy.isLoaded(
            loaded: loadedContext,
            requested: requestedContext,
            loadedGeneration: loadedGeneration,
            currentGeneration: contextGeneration
        )
    }

    private var visibleMutations: [PendingMutation] {
        isLoadedForCurrentContext ? mutations : []
    }

    private var visibleScheduled: [PendingScheduledSend] {
        isLoadedForCurrentContext ? scheduled : []
    }

    private func isCurrentContext(_ context: ScheduledOutboxContext, generation: Int) -> Bool {
        ScheduledOutboxSourcePolicy.isCurrent(
            requested: context,
            current: requestedContext,
            generation: generation,
            currentGeneration: contextGeneration,
            isCancelled: Task.isCancelled
        )
    }

    private func clearLoadedContext() {
        loadedContext = nil
        loadedGeneration = -1
        mutations = []
        scheduled = []
        notice = nil
        changingSchedule = nil
        sendingAgain = nil
        isRetrying = false
    }

    private func loadMutations(context: ScheduledOutboxContext, generation: Int) async {
        let owner = backend
        guard isCurrentContext(context, generation: generation) else { return }
        let values = await owner.extensionService(OutboxManaging.self)?.pendingMutations() ?? []
        guard isCurrentContext(context, generation: generation) else { return }
        let scheduledValues = owner.extensionService(ScheduledSendManaging.self)?.pendingScheduledSends() ?? []
        guard isCurrentContext(context, generation: generation),
              ObjectIdentifier(owner) == context.backendID else { return }
        mutations = values
        scheduled = ScheduledOutboxSourcePolicy.visibleEntries(
            scheduledValues,
            selectedSourceID: context.sourceID
        )
        loadedContext = context
        loadedGeneration = generation
    }

    private func changeSchedule(_ entry: PendingScheduledSend, to date: Date) async {
        let context = requestedContext
        let generation = contextGeneration
        guard isLoadedForCurrentContext,
              isCurrentContext(context, generation: generation),
              ScheduledOutboxSourcePolicy.visibleEntries([entry], selectedSourceID: context.sourceID)
              .contains(where: { $0.id == entry.id }) else { return }
        guard !isRetrying, let editor = backend.extensionService(ScheduledSendEditing.self) else { return }
        isRetrying = true
        notice = nil
        defer { if generation == contextGeneration { isRetrying = false } }
        var actionError: String?
        do {
            if entry.state == .needsReview {
                try await editor.retryReviewedScheduledSend(id: entry.id, for: date)
            } else {
                try await editor.rescheduleSend(id: entry.id, for: date)
            }
            guard isCurrentContext(context, generation: generation) else { return }
            if date <= Date() {
                await editor.deliverDueScheduledSends()
                guard isCurrentContext(context, generation: generation) else { return }
            }
        } catch {
            let summary = date <= Date()
                ? String(localized: "Couldn't send the message.", bundle: .module)
                : String(localized: "Couldn't change when the message is sent.", bundle: .module)
            actionError = summary.explained(by: error)
        }
        guard isCurrentContext(context, generation: generation) else { return }
        notice = actionError.map { OutboxNotice(message: $0, tone: .danger) }
        await loadMutations(context: context, generation: generation)
    }

    private func cancelSchedule(_ entry: PendingScheduledSend) async {
        let context = requestedContext
        let generation = contextGeneration
        guard isLoadedForCurrentContext,
              isCurrentContext(context, generation: generation),
              ScheduledOutboxSourcePolicy.visibleEntries([entry], selectedSourceID: context.sourceID)
              .contains(where: { $0.id == entry.id }) else { return }
        guard !isRetrying, let editor = backend.extensionService(ScheduledSendEditing.self) else { return }
        isRetrying = true
        notice = nil
        defer { if generation == contextGeneration { isRetrying = false } }
        var actionError: String?
        do {
            if try await editor.cancelScheduledSend(id: entry.id) == nil {
                actionError = String(
                    localized: "The message itself is gone, so there is no draft to go back to.", bundle: .module
                )
            }
            onScheduledSendCancelled?(entry.draftID)
        } catch {
            actionError = String(localized: "Couldn't move the message to Drafts.", bundle: .module).explained(by: error)
        }
        guard isCurrentContext(context, generation: generation) else { return }
        notice = actionError.map { OutboxNotice(message: $0, tone: .danger) }
        await loadMutations(context: context, generation: generation)
    }

    private func retryAll() async {
        let owner = backend
        let context = requestedContext
        let generation = contextGeneration
        guard isLoadedForCurrentContext, isCurrentContext(context, generation: generation), !isRetrying else { return }
        isRetrying = true
        notice = nil
        defer { if generation == contextGeneration { isRetrying = false } }
        let waiting = Set(mutations.map(\.id))
        await owner.replayOfflineMutations()
        guard isCurrentContext(context, generation: generation) else { return }
        await loadMutations(context: context, generation: generation)
        guard isCurrentContext(context, generation: generation) else { return }
        if visibleMutations.isEmpty && visibleScheduled.isEmpty {
            onClose?()
        } else if visibleMutations.contains(where: { waiting.contains($0.id) }) {
            notice = OutboxNotice(
                message: String(
                    localized: "Some changes couldn't be synced yet. Brev tries again by itself.", bundle: .module
                ),
                tone: .warning
            )
        }
    }

    private func discard(_ mutation: PendingMutation) async {
        let owner = backend
        let context = requestedContext
        let generation = contextGeneration
        guard isLoadedForCurrentContext, isCurrentContext(context, generation: generation),
              let manager = owner.extensionService(OutboxManaging.self) else { return }
        await manager.discardMutation(id: mutation.id)
        guard isCurrentContext(context, generation: generation) else { return }
        await loadMutations(context: context, generation: generation)
    }

    private func discardAll() async {
        let owner = backend
        let context = requestedContext
        let generation = contextGeneration
        guard isLoadedForCurrentContext, isCurrentContext(context, generation: generation),
              let manager = owner.extensionService(OutboxManaging.self) else { return }
        await manager.discardAllMutations()
        guard isCurrentContext(context, generation: generation) else { return }
        await loadMutations(context: context, generation: generation)
        guard isCurrentContext(context, generation: generation) else { return }
        if visibleScheduled.isEmpty { onClose?() }
    }
}
