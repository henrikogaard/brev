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

/// Changes made without a connection that the server later refused, to try
/// again or to forget. Opened from the account they belong to.
struct FailedChangesPage: View {
    @Environment(\.brevTheme) private var theme
    @State private var retrying: Set<ReplayConflict.ID> = []
    @State private var problem: String?
    @State private var isConfirming = false

    let account: BrevAccount
    let changes: [ReplayConflict]
    let locale: Locale
    /// Tries one change again, or all of them for `nil`, and says what went wrong.
    let onRetry: (ReplayConflict?) async -> String?
    /// Takes one change off the list, or all of them for `nil`. Nothing else is deleted.
    let onRemove: (ReplayConflict?) async -> Void
    /// Closes the page, also when nothing is left on it.
    let onClose: () -> Void

    static let title = String(localized: "Changes that didn’t go through", bundle: .module)
    private static let retryTitle = String(localized: "Try Again", bundle: .module)
    private static let removeTitle = String(localized: "Remove from the List", bundle: .module)
    private static let note = String(
        localized: "Brev couldn’t make these changes on the server. If one is a message you sent, look in Sent before you try again, so it isn’t sent twice.",
        bundle: .module
    )

    /// What the account's row says about them, or nothing when all is well.
    static func summary(count: Int) -> String? {
        count == 0 ? nil : String(localized: "\(count) changes didn’t go through", bundle: .module)
    }

    #if os(macOS)
    var body: some View {
        BrevDialog(Self.title, subtitle: account.emailAddress, systemImage: "exclamationmark.arrow.circlepath",
                   onClose: onClose) {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                Text(verbatim: Self.note)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                problemStatus
                SettingsList(changes, row: row)
                if changes.count > 1 { allButtons }
            }
        }
        .brevDialogSize(width: 520)
        .onChange(of: changes.isEmpty) { _, isEmpty in if isEmpty { onClose() } }
    }
    #else
    var body: some View {
        Form {
            Group {
                Section {
                    problemStatus
                    ForEach(changes, content: row)
                } footer: {
                    Text(verbatim: Self.note)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
                if changes.count > 1 { Section { allButtons } }
            }
            .listRowBackground(theme.bgPrimary.color)
        }
        .settingsFormChrome()
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: changes.isEmpty) { _, isEmpty in if isEmpty { onClose() } }
    }
    #endif

    @ViewBuilder
    private var problemStatus: some View {
        if let problem {
            BrevInlineStatus(message: problem, tone: .danger, onDismiss: { self.problem = nil }, lineLimit: nil)
                .settingsStatusPlacement()
        }
    }

    private func row(_ change: ReplayConflict) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: change.operationDescription)
                    .settingsListTitle()
                    .foregroundStyle(theme.textPrimary.color)
                Text(verbatim: change.failureReason)
                    .settingsListDetail()
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: change.detectedAt.formatted(
                    Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale)
                ))
                .settingsListDetail()
                .foregroundStyle(theme.textSecondary.color)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: BrevSpacing.sm)
            #if os(macOS)
            SettingsButton(Self.retryTitle) { retry(change) }
                .disabled(!retrying.isEmpty)
            SettingsIconButton(systemName: "trash", label: Self.removeTitle, isDestructive: true) { remove(change) }
            #else
            SettingsOverflowMenu(label: String(localized: "Actions for \(change.operationDescription)", bundle: .module)) {
                Button(Self.retryTitle, systemImage: "arrow.clockwise") { retry(change) }
                    .disabled(!retrying.isEmpty)
                Button(Self.removeTitle, systemImage: "trash", role: .destructive) { remove(change) }
            }
            #endif
        }
        #if os(iOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(Self.removeTitle, systemImage: "trash", role: .destructive) { remove(change) }
        }
        #endif
    }

    @ViewBuilder
    private var allButtons: some View {
        SettingsButtonRow {
            SettingsButton(
                retrying.isEmpty
                    ? String(localized: "Try All Again", bundle: .module)
                    : String(localized: "Trying…", bundle: .module)
            ) { retry(nil) }
                .disabled(!retrying.isEmpty)
            SettingsButton(
                String(localized: "removeAll.action", defaultValue: "Remove All…", bundle: .module)
            ) { isConfirming = true }
                .settingsConfirmation(
                    String(localized: "Remove all of them from the list?", bundle: .module),
                    message: String(localized: "Brev doesn’t try these changes again.", bundle: .module),
                    confirm: String(localized: "Remove All", bundle: .module),
                    isPresented: $isConfirming
                ) { Task { await onRemove(nil) } }
        }
    }

    private func retry(_ change: ReplayConflict?) {
        retrying = change.map { [$0.id] } ?? Set(changes.map(\.id))
        problem = nil
        Task {
            problem = await onRetry(change)
            retrying = []
        }
    }

    private func remove(_ change: ReplayConflict) {
        Task { await onRemove(change) }
    }
}
