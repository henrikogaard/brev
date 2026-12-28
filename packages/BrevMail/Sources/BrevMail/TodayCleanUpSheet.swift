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

import BrevDesign
import BrevThemes
import SwiftUI

/// The mail that can go, by kind. The user ticks what to clean up, and one
/// button archives it. It is undone like any other move.
struct TodayCleanUpSheet: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale

    let summary: QuickSweepSummary
    let onSweep: (QuickSweepAction) -> Void
    let onClose: () -> Void

    @State private var excluded: Set<QuickSweepCategory> = []

    /// One kind of mail with the messages found of it.
    struct CleanUpGroup: Identifiable, Equatable {
        let category: QuickSweepCategory
        let items: [QuickSweepMessageRef]

        var id: QuickSweepCategory { category }

        /// Who the messages are from, each sender once.
        var senders: String {
            var seen = Set<String>()
            return items.map(\.header.from.displayName).filter { seen.insert($0).inserted }.joined(separator: ", ")
        }
    }

    /// The kinds that have any messages.
    static func groups(_ summary: QuickSweepSummary) -> [CleanUpGroup] {
        [
            CleanUpGroup(category: .expiredSignIn, items: summary.expiredSignInItems),
            CleanUpGroup(category: .resolvedAlerts, items: summary.resolvedAlertItems),
            CleanUpGroup(category: .unreadPromotions, items: summary.unreadPromotionItems),
        ]
        .filter { !$0.items.isEmpty }
    }

    private var selected: [QuickSweepMessageRef] {
        summary.allItems.filter { !excluded.contains($0.category) }
    }

    private var title: String { String(localized: "Clean Up", bundle: .module) }
    private var intro: Text { Text("Choose what to clean up. You can undo it right after.", bundle: .module) }
    private var archiveTitle: String { String(localized: "Archive \(selected.count) Messages", bundle: .module) }
    private var trashTitle: String { String(localized: "Move to Trash", bundle: .module) }

    #if os(macOS)
    var body: some View {
        BrevDialog(title, systemImage: "archivebox") {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                intro
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: BrevSpacing.md) {
                    ForEach(Self.groups(summary)) { group in
                        Toggle(isOn: isIncluded(group.category)) { label(group) }
                            .toggleStyle(.checkbox)
                    }
                }
            }
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: archiveTitle,
                canConfirm: !selected.isEmpty,
                onCancel: onClose,
                onConfirm: { sweep(.archive) },
                leading: {
                    BrevButton(verbatim: trashTitle, style: .secondary) { sweep(.moveToTrash) }
                        .disabled(selected.isEmpty)
                }
            )
        }
        .brevDialogSize(width: 460)
    }
    #else
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Self.groups(summary)) { group in
                        Toggle(isOn: isIncluded(group.category)) { label(group) }
                    }
                } footer: {
                    intro.foregroundStyle(theme.textSecondary.color)
                }
                .brevSheetRow()
                Section {
                    Button(archiveTitle) { sweep(.archive) }
                        .foregroundStyle(theme.semanticAccent.color)
                    Button(trashTitle) { sweep(.moveToTrash) }
                        .foregroundStyle(theme.danger.color)
                }
                .disabled(selected.isEmpty)
                .brevDisabledFade(selected.isEmpty)
                .brevSheetRow()
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module), action: onClose)
                        .brevBarButton()
                }
            }
        }
        .brevSheetAppearance(theme)
    }
    #endif

    private func label(_ group: CleanUpGroup) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            HStack(spacing: BrevSpacing.xs) {
                Text(verbatim: group.category.title)
                    .foregroundStyle(theme.textPrimary.color)
                Text(group.items.count, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary.color)
            }
            .brevFont(.body)
            Text(verbatim: group.senders)
            #if os(macOS)
                .brevFont(.callout)
            #else
                .brevFont(.subheadline)
            #endif
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }

    private func isIncluded(_ category: QuickSweepCategory) -> Binding<Bool> {
        Binding(
            get: { !excluded.contains(category) },
            set: { if $0 { excluded.remove(category) } else { excluded.insert(category) } }
        )
    }

    private func sweep(_ disposition: QuickSweepDisposition) {
        let items = selected
        onClose()
        onSweep(QuickSweepAction(disposition: disposition, items: items))
    }
}

/// Every conversation in a group on the Today page.
struct TodayConversationsSheet: View {
    @Environment(\.brevTheme) private var theme

    let title: String
    let systemImage: String
    let rows: [TodayDigest.Row]
    let now: Date
    let onSelect: (TodayDigest.Row) -> Void
    let onClose: () -> Void

    var body: some View {
        #if os(macOS)
        BrevDialog(
            title, subtitle: String(localized: "\(rows.count) conversations", bundle: .module),
            systemImage: systemImage, scrolls: false, onClose: onClose
        ) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    TodayRows(items: rows) { TodayConversationRow(row: $0, now: now, onSelect: onSelect) }
                }
            }
        }
        .frame(width: 460, height: 460)
        #else
        NavigationStack {
            List(rows) { row in
                TodayConversationRow(row: row, now: now, onSelect: onSelect)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", bundle: .module), action: onClose)
                }
            }
        }
        .brevSheetAppearance(theme)
        #endif
    }
}
