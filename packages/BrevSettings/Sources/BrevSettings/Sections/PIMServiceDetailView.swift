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
import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

/// Copy for the dialogs that remove a source or an account with sources.
enum PIMSourceRemovalPresentation {
    static func message(for source: PIMSource, unsyncedChangeCount: Int) -> String {
        let message = String(
            localized: "Brev stops syncing \(source.displayName). Nothing is deleted from the server. A copy you keep on this device stays readable but is no longer updated.",
            bundle: .module
        )
        return appendingUnsyncedChanges(unsyncedChangeCount, to: message)
    }

    /// Adds how many offline changes the removal deletes, if any.
    static func appendingUnsyncedChanges(_ count: Int, to message: String) -> String {
        guard count > 0 else { return message }
        let loss = count == 1
            ? String(localized: "1 unsynced change will be lost.", bundle: .module)
            : String(localized: "\(count) unsynced changes will be lost.", bundle: .module)
        return message + " " + loss
    }
}

/// One connected calendar, contacts or tasks service: signing in again, whether
/// it syncs and may be edited, which calendars show, and removing it.
struct PIMServiceDetailView: View {
    @Environment(\.brevTheme) private var theme
    #if os(macOS)
    @Environment(\.dismiss) private var dismiss
    #endif

    let source: PIMSource
    let model: PIMSourceSettingsModel

    @State private var credentials: PIMDAVConnectForm
    @State private var isConfirmingRemoval = false
    /// Offline changes the removal would delete, counted before it asks.
    @State private var unsyncedChangeCount = 0

    init(source: PIMSource, model: PIMSourceSettingsModel) {
        self.source = source
        self.model = model
        _credentials = State(initialValue: Self.emptyCredentials(for: source))
    }

    /// An account's service is named after its address, which is the usual username.
    private static func emptyCredentials(for source: PIMSource) -> PIMDAVConnectForm {
        var form = PIMDAVConnectForm()
        if source.displayName.contains("@") { form.username = source.displayName }
        return form
    }

    /// A service of a mail account is named for what it is; a server of its own
    /// for what the user called it.
    private var title: String {
        source.linkedAccountID == nil ? source.displayName : source.kind.serviceTitle
    }

    private var subtitle: String {
        source.linkedAccountID == nil ? source.kind.serviceTitle : source.displayName
    }

    private var service: PIMServicePresentation { PIMServicePresentation(source: source) }

    private var collections: [PIMCollection] { model.collectionsBySource[source.id] ?? [] }

    private var isBusy: Bool {
        model.pendingSourceID == source.id
            || (source.provider == .google && model.pendingGoogleAccountID == source.linkedAccountID)
    }

    /// The password fields open by themselves when nothing else helps, and on
    /// request after another failure. Google signs in through its own page.
    private var asksForPassword: Bool {
        guard source.provider != .google, service.canSignInAgain else { return false }
        return source.status != .failed || model.credentialSheetSource?.id == source.id
    }

    // MARK: - Actions

    private func syncNow() {
        Task { await model.refreshAndSync(sourceID: source.id) }
    }

    private func signInAgain() {
        Task { await model.reconnect(source.id) }
    }

    private func submitCredentials() {
        Task {
            guard await model.reconnect(sourceID: source.id, form: credentials) else { return }
            credentials = Self.emptyCredentials(for: source)
            model.credentialSheetSource = nil
            await model.syncNow(sourceID: source.id)
        }
    }

    private func askBeforeRemoving() {
        Task {
            unsyncedChangeCount = await model.unsyncedChangeCount(for: [source.id])
            isConfirmingRemoval = true
        }
    }

    // MARK: - Parts

    /// What is wrong, if anything, with the one action that can fix it.
    @ViewBuilder
    private var notice: some View {
        if let message = model.lastError ?? attentionMessage {
            let action = noticeAction
            BrevInlineStatus(
                message: message,
                tone: .warning,
                actionTitle: action?.title,
                onAction: action?.run,
                lineLimit: nil
            )
        }
    }

    private var attentionMessage: String? {
        guard service.needsAttention else { return nil }
        switch source.status {
        case .authenticationRequired:
            return String(localized: "The sign-in no longer works. Sign in again to keep this up to date.", bundle: .module)
        case .disconnected:
            return String(localized: "This isn’t being updated. Sign in again to connect it.", bundle: .module)
        case .permissionLimited:
            return service.detail
                ?? String(localized: "Your provider lets Brev see only part of this.", bundle: .module)
        default:
            return service.detail ?? String(localized: "The last sync didn’t finish.", bundle: .module)
        }
    }

    private var noticeAction: (title: String, run: () -> Void)? {
        guard !isBusy, !asksForPassword else { return nil }
        if source.status == .failed {
            return (String(localized: "Try Again", bundle: .module), syncNow)
        }
        return service.canSignInAgain ? (Self.signInAgainTitle, signInAgain) : nil
    }

    private static let signInAgainTitle = String(localized: "Sign in again", bundle: .module)

    private var syncTitle: String { String(localized: "Sync automatically", bundle: .module) }

    private var editingNote: String {
        switch source.kind {
        case .calendar: String(localized: "Create, change and delete events from Brev.", bundle: .module)
        case .contacts: String(localized: "Create, change and delete contacts from Brev.", bundle: .module)
        case .tasks: String(localized: "Create, change and delete tasks from Brev.", bundle: .module)
        }
    }

    private var isSynced: Binding<Bool> {
        Binding(
            get: { source.syncEnabled },
            set: { isOn in Task { await model.setSyncEnabled(isOn, for: source.id) } }
        )
    }

    private var isEditable: Binding<Bool> {
        Binding(
            get: { model.isWriteEnabled(sourceID: source.id) },
            set: { isOn in Task { await model.setWriteEnabled(isOn, for: source.id) } }
        )
    }

    private func isShown(_ collection: PIMCollection) -> Binding<Bool> {
        Binding(
            get: { collection.isVisible },
            set: { isOn in
                Task { await model.setCollectionVisible(isOn, collectionID: collection.id, sourceID: source.id) }
            }
        )
    }

    private func collectionLabel(_ collection: PIMCollection) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            // Contact groups and most task lists have no colour of their own.
            if source.kind == .calendar || collection.colorHex != nil {
                Circle()
                    .fill((collection.colorHex.map { BrevColor($0) } ?? theme.textSecondary).color)
                    .frame(width: 9, height: 9)
                    .accessibilityHidden(true)
            }
            Text(verbatim: collection.displayName)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
            if collection.isPrimary {
                Text("Primary", bundle: .module)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if collection.isReadOnly {
                Image(systemName: "lock")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityLabel(Text("Read-only", bundle: .module))
            }
        }
    }

    private var emptyCollectionsNote: String {
        String(localized: "Nothing found here yet. Sync now to look again.", bundle: .module)
    }

    private var showsCollections: Bool {
        !collections.isEmpty || (service.canSyncNow && model.canManageCollections)
    }

    // MARK: - Body

    #if os(macOS)
    var body: some View {
        BrevDialog(title, subtitle: subtitle, systemImage: source.kind.serviceSymbolName) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                notice
                if asksForPassword {
                    PIMCredentialFields(form: $credentials)
                } else {
                    switches
                    if showsCollections { collectionList }
                }
            }
        } footer: {
            footer
        }
        .brevDialogSize(width: 440)
        .onDisappear { model.credentialSheetSource = nil }
    }

    private var switches: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            if service.canToggleSync {
                checkbox(
                    syncTitle, note: String(localized: "Keeps the copy on this Mac up to date.", bundle: .module), isOn: isSynced
                )
            }
            if model.canToggleWrite(sourceID: source.id) {
                checkbox(String(localized: "Allow editing", bundle: .module), note: editingNote, isOn: isEditable)
            }
        }
        .disabled(isBusy)
    }

    private func checkbox(_ title: String, note: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: title)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                Text(verbatim: note)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
        .accessibilityLabel(title)
        .accessibilityHint(note)
    }

    private var collectionList: some View {
        BrevFormField(source.kind.collectionsTitle, note: collections.isEmpty ? emptyCollectionsNote : nil) {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                ForEach(collections) { collection in
                    Toggle(isOn: isShown(collection)) { collectionLabel(collection) }
                        .toggleStyle(.checkbox)
                }
            }
            .padding(.top, BrevSpacing.xxs)
            .disabled(isBusy)
        }
    }

    @ViewBuilder
    private var footer: some View {
        if asksForPassword {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: String(localized: "Sign in", bundle: .module),
                canConfirm: credentials.resolvedCredential() != nil && !isBusy,
                onCancel: { dismiss() },
                onConfirm: submitCredentials
            ) {
                removeButton
            }
        } else {
            BrevDialogActions(
                cancelTitle: nil,
                confirmTitle: String(localized: "Done", bundle: .module),
                onCancel: { dismiss() },
                onConfirm: { dismiss() }
            ) {
                removeButton
                if service.canSyncNow, model.canSyncNow(sourceID: source.id) {
                    BrevButton(verbatim: String(localized: "Sync Now", bundle: .module), style: .secondary, action: syncNow)
                        .disabled(isBusy)
                }
                if isBusy {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    private var removeButton: some View {
        BrevButton(
            verbatim: String(localized: "removeSource.menu", bundle: .module),
            style: .secondary,
            action: askBeforeRemoving
        )
        .disabled(isBusy || !service.canRemove)
        .modifier(removalQuestion)
    }
    #else
    var body: some View {
        Form {
            Group {
                if model.lastError != nil || service.needsAttention {
                    Section { notice.brevInlineStatusPlacement(.row) }
                }
                if asksForPassword {
                    Section {
                        PIMCredentialFields(form: $credentials)
                        Button(String(localized: "Sign in", bundle: .module), action: submitCredentials)
                            .foregroundStyle(theme.semanticAccent.color)
                            .disabled(credentials.resolvedCredential() == nil || isBusy)
                    } footer: {
                        footnote(PIMCredentialFields.note)
                    }
                } else {
                    switches
                    if showsCollections { collectionList }
                    syncSection
                }
                removalSection
            }
            .listRowBackground(theme.bgPrimary.color)
            .listRowSeparatorTint(theme.separator.color)
        }
        .settingsFormChrome()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { model.credentialSheetSource = nil }
    }

    private func footnote(_ text: String) -> some View {
        Text(verbatim: text)
            .brevFont(.footnote)
            .foregroundStyle(theme.textSecondary.color)
    }

    private func heading(_ text: String) -> some View {
        Text(verbatim: text)
            .textCase(nil)
            .brevFont(.footnote)
            .foregroundStyle(theme.textSecondary.color)
    }

    @ViewBuilder
    private var switches: some View {
        let canEdit = model.canToggleWrite(sourceID: source.id)
        if service.canToggleSync || canEdit {
            Section {
                if service.canToggleSync {
                    Toggle(syncTitle, isOn: isSynced)
                }
                if canEdit {
                    Toggle(String(localized: "Allow editing", bundle: .module), isOn: isEditable)
                        .accessibilityHint(editingNote)
                }
            } header: {
                heading(subtitle)
            } footer: {
                if canEdit { footnote(editingNote) }
            }
            .brevFont(.body)
            .foregroundStyle(theme.textPrimary.color)
            .tint(theme.accent.color)
            .disabled(isBusy)
        }
    }

    private var collectionList: some View {
        Section {
            ForEach(collections) { collection in
                Toggle(isOn: isShown(collection)) { collectionLabel(collection) }
            }
            if collections.isEmpty {
                Text(verbatim: emptyCollectionsNote)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
            }
        } header: {
            heading(source.kind.collectionsTitle)
        }
        .tint(theme.accent.color)
        .disabled(isBusy)
    }

    @ViewBuilder
    private var syncSection: some View {
        if service.canSyncNow, model.canSyncNow(sourceID: source.id) {
            Section {
                Button(action: syncNow) {
                    HStack {
                        Text("Sync Now", bundle: .module)
                        if isBusy {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .foregroundStyle((isBusy ? theme.textSecondary : theme.semanticAccent).color)
                .disabled(isBusy)
            }
        }
    }

    private var removalSection: some View {
        Section {
            Button(String(localized: "removeSource.menu", bundle: .module), role: .destructive, action: askBeforeRemoving)
                .disabled(isBusy || !service.canRemove)
                .modifier(removalQuestion)
        } footer: {
            footnote(String(localized: "Nothing is deleted from the server.", bundle: .module))
        }
    }
    #endif

    private var removalQuestion: PIMServiceRemovalQuestion {
        PIMServiceRemovalQuestion(
            title: title,
            message: PIMSourceRemovalPresentation.message(for: source, unsyncedChangeCount: unsyncedChangeCount),
            isPresented: $isConfirmingRemoval
        ) { deleteCopy in
            Task { await model.remove(sourceID: source.id, deleteCachedContent: deleteCopy) }
        }
    }
}

/// Asks whether the copy on this device goes too (ADR-0072).
private struct PIMServiceRemovalQuestion: ViewModifier {
    let title: String
    let message: String
    @Binding var isPresented: Bool
    let onRemove: (_ deleteCopy: Bool) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            String(localized: "Remove \(title) from Brev?", bundle: .module),
            isPresented: $isPresented,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Remove and keep a copy", bundle: .module)) { onRemove(false) }
            Button(String(localized: "Remove and delete the copy", bundle: .module), role: .destructive) { onRemove(true) }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text(verbatim: message)
        }
    }
}
