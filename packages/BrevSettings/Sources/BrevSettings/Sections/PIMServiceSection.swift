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

/// The page of one connected calendar, contacts or tasks service. It closes when
/// the service is removed.
struct PIMServiceSection: View {
    @Environment(SettingsNavigationState.self) private var navigation: SettingsNavigationState?
    let sourceID: PIMSource.ID
    let model: PIMSourceSettingsModel
    /// The service as it last was, shown while the page closes after a removal.
    @State private var lastSource: PIMSource?

    /// The heading above the page: what a service of a mail account is, and the
    /// name of a server of its own.
    static func title(for source: PIMSource) -> String {
        source.linkedAccountID == nil ? source.displayName : source.kind.serviceTitle
    }

    var body: some View {
        let source = model.sources.first { $0.id == sourceID }
        Group {
            if let shown = source ?? lastSource {
                PIMServicePage(source: shown, model: model)
            } else {
                SectionScaffold(title: SettingsSubpage.service(sourceID).title) {
                    SettingsGroup {
                        if model.isLoading {
                            SettingsProgressRow(String(localized: "Loading…", bundle: .module))
                        } else {
                            SettingsEmptyRow(String(localized: "This is no longer connected.", bundle: .module))
                        }
                    }
                }
            }
        }
        .loadsPIMSources(model)
        // What went wrong with another service has nothing to do with this one.
        .onAppear { model.dismissError() }
        .onDisappear { model.credentialSheetSource = nil }
        .onChange(of: source, initial: true) { _, source in
            if let source {
                lastSource = source
            } else if lastSource != nil, navigation?.place.path.last == .service(sourceID) {
                navigation?.back()
            }
        }
    }
}

/// Signing in again, whether the service syncs and may be edited, which of its
/// calendars or lists show, and removing it.
private struct PIMServicePage: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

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

    private var title: String { PIMServiceSection.title(for: source) }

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

    var body: some View {
        SectionScaffold(
            title: title,
            subtitle: source.linkedAccountID == nil ? source.kind.serviceTitle : source.displayName
        ) {
            SettingsGroupStack {
                noticeGroup
                if asksForPassword {
                    signInGroup
                } else {
                    switchesGroup
                    collectionsGroup
                }
                actionsGroup
            }
        }
        .confirmationDialog(
            String(localized: "Remove \(title) from Brev?", bundle: .module),
            isPresented: $isConfirmingRemoval,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Remove and Keep a Copy", bundle: .module)) { remove(deletingCopy: false) }
            Button(String(localized: "Remove and Delete the Copy", bundle: .module), role: .destructive) {
                remove(deletingCopy: true)
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text(verbatim: PIMSourceRemovalPresentation.message(for: source, unsyncedChangeCount: unsyncedChangeCount))
        }
    }

    // MARK: - What is wrong

    /// What is wrong, if anything, with the one action that can fix it.
    @ViewBuilder
    private var noticeGroup: some View {
        if let message = model.lastError ?? attentionMessage {
            let action = noticeAction
            SettingsGroup {
                BrevInlineStatus(
                    message: message, tone: .warning, actionTitle: action?.title, onAction: action?.run, lineLimit: nil
                )
                .settingsStatusPlacement()
            }
        }
    }

    private var attentionMessage: String? {
        guard service.needsAttention else { return nil }
        switch source.status {
        case .authenticationRequired:
            return String(localized: "The sign-in no longer works. Sign in again to keep this up to date.", bundle: .module)
        case .disconnected:
            return String(localized: "This isn't being updated. Sign in again to connect it.", bundle: .module)
        case .permissionLimited:
            return service.detail
                ?? String(localized: "Your provider lets Brev see only part of this.", bundle: .module)
        default:
            return service.detail ?? String(localized: "The last sync didn't finish.", bundle: .module)
        }
    }

    private var noticeAction: (title: String, run: () -> Void)? {
        guard !isBusy, !asksForPassword else { return nil }
        if source.status == .failed {
            return (String(localized: "Try Again", bundle: .module), syncNow)
        }
        guard service.canSignInAgain else { return nil }
        return (String(localized: "signInAgain.action", bundle: .module), signInAgain)
    }

    private var signInGroup: some View {
        SettingsListGroup(
            title: String(localized: "Sign in again", bundle: .module),
            subtitle: settingsPhoneNote(PIMCredentialFields.note)
        ) {
            PIMCredentialFields(form: $credentials)
        } actions: {
            SettingsButton(String(localized: "Sign In", bundle: .module), style: .primary, action: signIn)
                .disabled(credentials.resolvedCredential() == nil || isBusy)
        }
    }

    // MARK: - Choices

    private var editingNote: String {
        switch source.kind {
        case .calendar: String(localized: "Create, change and delete events from Brev.", bundle: .module)
        case .contacts: String(localized: "Create, change and delete contacts from Brev.", bundle: .module)
        case .tasks: String(localized: "Create, change and delete tasks from Brev.", bundle: .module)
        }
    }

    @ViewBuilder
    private var switchesGroup: some View {
        let canEdit = model.canToggleWrite(sourceID: source.id)
        if service.canToggleSync || canEdit {
            SettingsGroup(subtitle: canEdit ? settingsPhoneNote(editingNote) : "") {
                if service.canToggleSync {
                    SettingsToggleRow(
                        title: String(localized: "Sync automatically", bundle: .module),
                        subtitle: String(localized: "Keeps the copy on this device up to date.", bundle: .module),
                        isOn: Binding(
                            get: { source.syncEnabled },
                            set: { isOn in Task { await model.setSyncEnabled(isOn, for: source.id) } }
                        ),
                        isEnabled: !isBusy
                    )
                }
                if canEdit {
                    SettingsToggleRow(
                        title: String(localized: "Allow editing", bundle: .module),
                        subtitle: editingNote,
                        isOn: Binding(
                            get: { model.isWriteEnabled(sourceID: source.id) },
                            set: { isOn in Task { await model.setWriteEnabled(isOn, for: source.id) } }
                        ),
                        isEnabled: !isBusy
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var collectionsGroup: some View {
        if !collections.isEmpty || (service.canSyncNow && model.canManageCollections) {
            SettingsGroup(title: source.kind.collectionsTitle) {
                if collections.isEmpty {
                    SettingsEmptyRow(String(localized: "Nothing found here yet. Sync now to look again.", bundle: .module))
                }
                ForEach(collections) { collection in
                    Toggle(isOn: isShown(collection)) {
                        collectionLabel(collection)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .settingsSwitchStyle()
                    .disabled(isBusy)
                }
            }
        }
    }

    private func isShown(_ collection: PIMCollection) -> Binding<Bool> {
        Binding(
            get: { collection.isVisible },
            set: { isOn in
                Task { await model.setCollectionVisible(isOn, collectionID: collection.id, sourceID: source.id) }
            }
        )
    }

    /// A lock tells the ones that can't be changed from those that can. When it is all of them, "Allow editing" says it.
    private func showsLock(_ collection: PIMCollection) -> Bool {
        collection.isReadOnly && collections.contains { !$0.isReadOnly }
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
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: BrevSpacing.sm))
            layout {
                Text(verbatim: collection.displayName)
                    .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if collection.isPrimary {
                    Text("Primary", bundle: .module)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            if showsLock(collection) {
                Image(systemName: "lock")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityLabel(Text("Read-only", bundle: .module))
            }
        }
    }

    // MARK: - Actions

    private var actionsGroup: some View {
        SettingsActionGroup(phoneNote: String(localized: "Nothing is deleted from the server.", bundle: .module)) {
            if service.canSyncNow, !asksForPassword, model.canSyncNow(sourceID: source.id) {
                SettingsButton(
                    isBusy
                        ? String(localized: "Syncing…", bundle: .module)
                        : String(localized: "Sync Now", bundle: .module),
                    action: syncNow
                )
            }
            if source.status == .failed, service.canSignInAgain, !asksForPassword {
                SettingsButton(String(localized: "signInAgain.action", bundle: .module), action: signInAgain)
            }
            #if os(macOS)
            if isBusy { ProgressView().controlSize(.small) }
            #endif
            SettingsButtonSpacer()
            SettingsButton(
                String(localized: "removeSource.menu", bundle: .module),
                style: settingsDestructiveStyle,
                action: askBeforeRemoving
            )
            .disabled(!service.canRemove)
        }
        .disabled(isBusy)
    }

    private func syncNow() {
        Task { await model.refreshAndSync(sourceID: source.id) }
    }

    /// Google signs in on its own page. Another server needs the password again.
    private func signInAgain() {
        Task { await model.reconnect(source.id) }
    }

    private func signIn() {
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

    private func remove(deletingCopy: Bool) {
        Task { await model.remove(sourceID: source.id, deleteCachedContent: deletingCopy) }
    }
}
