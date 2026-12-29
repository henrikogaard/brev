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

/// The page with changes made without a connection that the server later
/// refused, to try again or to forget. Opened from the account they belong to.
struct FailedChangesSection: View {
    @Environment(\.brevTheme) private var theme
    @Environment(SettingsNavigationState.self) private var navigation: SettingsNavigationState?
    @State private var retrying: Set<ReplayConflict.ID> = []
    @State private var problem: String?
    @State private var isConfirming = false

    let account: BrevAccount
    let model: AccountsSettingsModel
    let locale: Locale

    static let title = String(localized: "Changes that didn't go through", bundle: .module)
    private static let retryTitle = String(localized: "Try Again", bundle: .module)
    private static let removeTitle = String(localized: "Remove from the List", bundle: .module)
    private var note: String {
        canRetry
            ? String(
                localized: "Brev couldn't make these changes on the server. If one is a message you sent, look in Sent before you try again, so it isn't sent twice.",
                bundle: .module
            )
            : String(
                localized: "Brev couldn't make these changes on the server. Make them again if you still want them.",
                bundle: .module
            )
    }

    /// What the account's row says about them, or nothing when all is well.
    static func summary(count: Int) -> String? {
        count == 0 ? nil : String(localized: "\(count) changes didn't go through", bundle: .module)
    }

    private var changes: [ReplayConflict] { model.conflicts[account.id] ?? [] }
    private var canRetry: Bool { model.canRetryChanges(of: account) }

    var body: some View {
        SectionScaffold(title: Self.title, subtitle: account.emailAddress) {
            SettingsListGroup(subtitle: note) {
                if let problem {
                    BrevInlineStatus(
                        message: problem, tone: .danger, onDismiss: { self.problem = nil }, lineLimit: nil
                    )
                    .settingsStatusPlacement()
                }
                if changes.isEmpty {
                    SettingsEmptyRow(String(localized: "Everything has reached the server.", bundle: .module))
                }
                ForEach(changes) { row($0) }
            } actions: {
                if changes.count > 1 { allButtons }
            }
        }
        .settingsConfirmation(
            String(localized: "Remove all of them from the list?", bundle: .module),
            message: String(localized: "Brev doesn't try these changes again.", bundle: .module),
            confirm: String(localized: "Remove All", bundle: .module),
            isPresented: $isConfirming
        ) { Task { await model.dismissAllConflicts(of: account) } }
        .task(id: account.id) { await model.load() }
        .onChange(of: changes.isEmpty) { _, isEmpty in
            // The last one is gone, so there is nothing left to do here.
            if isEmpty, navigation?.place.path.last == .failedChanges(account.id) { navigation?.back() }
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
                Text(verbatim: change.detectedAt.formatted(
                    Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale)
                ))
                .settingsListDetail()
                .foregroundStyle(theme.textSecondary.color)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            #if os(macOS)
            if canRetry {
                SettingsButton(Self.retryTitle) { retry(change) }
                    .disabled(!retrying.isEmpty)
            }
            removeButton(change)
            #else
            if canRetry {
                BrevOverflowMenu(
                    label: String(localized: "Actions for \(change.operationDescription)", bundle: .module)
                ) {
                    Button(Self.retryTitle, systemImage: "arrow.clockwise") { retry(change) }
                        .disabled(!retrying.isEmpty)
                    Button(Self.removeTitle, systemImage: "trash", role: .destructive) { remove(change) }
                }
            } else {
                removeButton(change)
            }
            #endif
        }
        #if os(iOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(Self.removeTitle, systemImage: "trash", role: .destructive) { remove(change) }
        }
        #endif
    }

    private func removeButton(_ change: ReplayConflict) -> some View {
        SettingsIconButton(systemName: "trash", label: Self.removeTitle, isDestructive: true) { remove(change) }
    }

    @ViewBuilder
    private var allButtons: some View {
        if canRetry {
            SettingsButton(
                retrying.isEmpty
                    ? String(localized: "Try All Again", bundle: .module)
                    : String(localized: "Trying…", bundle: .module)
            ) { retry(nil) }
                .disabled(!retrying.isEmpty)
        }
        SettingsButtonSpacer()
        SettingsButton(
            String(localized: "removeAll.action", defaultValue: "Remove All…", bundle: .module),
            style: settingsDestructiveStyle
        ) { isConfirming = true }
    }

    private func retry(_ change: ReplayConflict?) {
        retrying = change.map { [$0.id] } ?? Set(changes.map(\.id))
        problem = nil
        Task {
            problem = await model.retry(change, of: account)
            retrying = []
        }
    }

    private func remove(_ change: ReplayConflict) {
        Task { await model.dismissConflict(change, of: account) }
    }
}
