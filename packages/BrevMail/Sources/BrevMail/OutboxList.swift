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

/// Something the Outbox has to say about the last press.
struct OutboxNotice: Equatable {
    let message: String
    let tone: BrevInlineStatusTone
}

/// What waits in the Outbox: scheduled messages, then changes the server doesn't
/// have yet. It draws plain values; ``OutboxView`` loads them and does the work.
struct OutboxList: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale

    let scheduled: [PendingScheduledSend]
    let changes: [PendingMutation]
    /// The account's folders, for the names in “Move to …”.
    let folders: [Folder]
    let notice: OutboxNotice?
    let isBusy: Bool
    let canEditSchedules: Bool
    let onChangeTime: (PendingScheduledSend) -> Void
    let onMoveToDrafts: (PendingScheduledSend) -> Void
    let onDiscard: (PendingMutation) -> Void
    let onDiscardAll: () -> Void
    let onSync: () -> Void

    @State private var confirmsDiscardAll = false

    var body: some View {
        if scheduled.isEmpty, changes.isEmpty, notice == nil {
            BrevEmptyState(
                title: String(localized: "Nothing is waiting", bundle: .module),
                message: String(
                    localized: "Scheduled messages and changes waiting to sync appear here.", bundle: .module
                ),
                systemImage: "checkmark.circle"
            )
        } else {
            list
        }
    }

    #if os(macOS)
    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                if let notice {
                    BrevInlineStatus(message: notice.message, tone: notice.tone, lineLimit: nil)
                        .brevInlineStatusPlacement(.form)
                }
                if !scheduled.isEmpty {
                    section(scheduledTitle, items: scheduled) { scheduledRow($0) }
                }
                if !changes.isEmpty {
                    section(changesTitle, items: changes) { change in
                        BrevRemovableRow(removeLabel: discardTitle) { onDiscard(change) } content: { changeText(change) }
                    }
                    HStack(spacing: BrevSpacing.sm) {
                        discardAllButton
                        Spacer(minLength: BrevSpacing.sm)
                        BrevButton(verbatim: syncTitle, style: .secondary, size: .compact, action: onSync)
                    }
                    .disabled(isBusy)
                }
            }
            .padding(BrevSpacing.lg)
        }
    }

    private func section<Item: Identifiable>(
        _ title: String,
        items: [Item],
        @ViewBuilder row: @escaping (Item) -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Text(verbatim: title)
                .brevFont(.callout)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    row(item)
                        .padding(.horizontal, BrevSpacing.md)
                        .padding(.vertical, BrevSpacing.sm)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if item.id != items.last?.id {
                        BrevDivider().padding(.leading, BrevSpacing.md)
                    }
                }
            }
            .brevQuietSurface()
        }
    }

    private var discardAllButton: some View {
        BrevButton(verbatim: discardAllTitle, style: .secondary, size: .compact) { confirmsDiscardAll = true }
            .modifier(DiscardAllQuestion(isPresented: $confirmsDiscardAll, onDiscard: onDiscardAll))
    }
    #else
    private var list: some View {
        List {
            if let notice {
                Section {
                    BrevInlineStatus(message: notice.message, tone: notice.tone, lineLimit: nil)
                        .brevInlineStatusPlacement(.form)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            if !scheduled.isEmpty {
                Section {
                    ForEach(scheduled) { scheduledRow($0) }
                } header: {
                    Text(verbatim: scheduledTitle).brevGroupCaption()
                }
                .brevSheetRow()
            }
            if !changes.isEmpty {
                Section {
                    ForEach(changes) { change in
                        changeText(change)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    onDiscard(change)
                                } label: {
                                    Label(discardTitle, systemImage: "trash")
                                }
                            }
                    }
                } header: {
                    Text(verbatim: changesTitle).brevGroupCaption()
                }
                .brevSheetRow()
                Section {
                    Button(action: onSync) {
                        HStack {
                            Text(verbatim: syncTitle)
                            Spacer()
                            if isBusy { ProgressView().controlSize(.small) }
                        }
                    }
                    .foregroundStyle(theme.semanticAccent.color)
                    Button { confirmsDiscardAll = true } label: { Text(verbatim: discardAllTitle) }
                        .foregroundStyle(theme.danger.color)
                        .modifier(DiscardAllQuestion(isPresented: $confirmsDiscardAll, onDiscard: onDiscardAll))
                }
                .disabled(isBusy)
                .brevDisabledFade(isBusy)
                .brevSheetRow()
            }
        }
        .listStyle(.insetGrouped)
    }
    #endif

    private var scheduledTitle: String { String(localized: "Scheduled", bundle: .module) }
    private var changesTitle: String { String(localized: "Waiting to sync", bundle: .module) }
    private var discardTitle: String { String(localized: "Discard", bundle: .module) }
    private var discardAllTitle: String { String(localized: "Discard All…", bundle: .module) }
    private var syncTitle: String {
        isBusy ? String(localized: "Syncing…", bundle: .module) : String(localized: "Sync Now", bundle: .module)
    }

    private func scheduledRow(_ entry: PendingScheduledSend) -> some View {
        ScheduledOutboxRow(
            entry: entry,
            isBusy: isBusy,
            canEdit: canEditSchedules,
            onChange: { onChangeTime(entry) },
            onMoveToDrafts: { onMoveToDrafts(entry) }
        )
    }

    private func changeText(_ change: PendingMutation) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(verbatim: change.kind.operationDescription(in: folders))
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
            let since = Text("Waiting since \(Self.time(of: change.createdAt, locale: locale))", bundle: .module)
            if change.messageIDs.isEmpty {
                since.outboxDetail()
            } else {
                FactPair(first: Text("\(change.messageIDs.count) messages", bundle: .module), second: since)
                    .outboxDetail()
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The time of a change made today, and the day before the time of an older one.
    static func time(of date: Date, calendar: Calendar = .current, locale: Locale) -> String {
        let time = Date.FormatStyle(date: nil, time: nil, locale: locale).hour().minute()
        return date.formatted(calendar.isDateInToday(date) ? time : time.day().month(.abbreviated))
    }
}

extension View {
    /// The second line of an Outbox row.
    func outboxDetail() -> some View {
        modifier(OutboxDetail())
    }
}

private struct OutboxDetail: ViewModifier {
    @Environment(\.brevTheme) private var theme

    func body(content: Content) -> some View {
        content
        #if os(macOS)
        .brevFont(.footnote)
        #else
        .brevFont(.subheadline)
        #endif
        .foregroundStyle(theme.textSecondary.color)
    }
}

/// The question before every waiting change is dropped, the same on every device.
private struct DiscardAllQuestion: ViewModifier {
    @Binding var isPresented: Bool
    let onDiscard: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            String(localized: "Discard all changes waiting to sync?", bundle: .module),
            isPresented: $isPresented,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Discard Changes", bundle: .module), role: .destructive, action: onDiscard)
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text("The changes are not made on the server. Scheduled messages are not affected.", bundle: .module)
        }
    }
}
