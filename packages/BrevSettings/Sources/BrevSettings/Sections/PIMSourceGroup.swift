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

// MARK: - Row presentation

/// Everything a source row displays, derived from the record and the
/// shared status presenter (ADR-0072). Action availability is decided
/// here so the view never interprets lifecycle state itself.
struct PIMSourceRowPresentation: Sendable, Hashable, Identifiable {
    static let syncToggleTitle = String(
        localized: "Background sync",
        bundle: .module
    )
    static let editingToggleTitle = String(
        localized: "Allow editing",
        bundle: .module
    )

    let id: PIMSource.ID
    let displayName: String
    /// "Provider · Kind" — e.g. "CalDAV · Calendar".
    let subtitle: String
    /// Menu title for the reconnect action — OAuth-backed sources name
    /// the grant they re-run, credential-backed ones the sheet they open.
    let reconnectTitle: String
    let statusTitle: String
    let statusSymbolName: String
    let statusDetail: String?
    let syncEnabled: Bool
    let canToggleSync: Bool
    let canDisconnect: Bool
    let canReconnect: Bool
    let canRemove: Bool
    /// Whether the source can refresh its collection list — connected or
    /// retryable after a failure.
    let canRefreshCollections: Bool
    /// Whether the source can run an item sync now — sources that
    /// finished connecting, plus retryable failures.
    let canSyncNow: Bool

    init(source: PIMSource) {
        let status = PIMSourceStatusPresenter.presentation(for: source.status)
        id = source.id
        displayName = source.displayName
        subtitle = Self.subtitle(provider: source.provider, kind: source.kind)
        reconnectTitle = source.provider == .google
            ? String(localized: "Re-authorize with Google…", bundle: .module)
            : String(localized: "Reconnect…", bundle: .module)
        statusTitle = status.title
        statusSymbolName = status.symbolName
        statusDetail = source.statusDetail
        syncEnabled = source.syncEnabled

        let connected: Set<PIMSourceStatus> = [.ready, .syncing, .permissionLimited]
        canToggleSync = connected.contains(source.status) || (source.status == .failed && source.syncEnabled)
        canDisconnect = connected.contains(source.status)
        canReconnect = [.disconnected, .authenticationRequired, .failed].contains(source.status)
        canRemove = source.status != .connecting
        canRefreshCollections = connected.contains(source.status)
            || source.status == .failed
        canSyncNow = connected.contains(source.status)
            || source.status == .failed
    }

    private static func subtitle(provider: PIMSourceProvider, kind: PIMSourceKind) -> String {
        let providerTitle = switch provider {
        case .google: String(localized: "Google", bundle: .module)
        case .calDAV: "CalDAV"
        case .cardDAV: "CardDAV"
        }
        return providerTitle + " · " + kind.settingsTitle
    }
}

/// Copy for the dialogs that remove a source or an account with sources.
enum PIMSourceRemovalPresentation {
    static func message(for source: PIMSource, unsyncedChangeCount: Int) -> String {
        let message = String(
            localized: "Brev stops all work for \(source.displayName) and deletes its unsent drafts. Provider data is never deleted. A kept cache stays readable but disconnected.",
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

// MARK: - One source

/// One connected calendar, contact or task source: its state, what may be done
/// with it and which of its calendars or lists Brev shows.
///
/// Rows report state through the shared presenter and offer the lifecycle
/// actions valid for that state: sync opt-in, disconnect, reconnect, and
/// removal with the ADR-0072 two-step cache choice.
struct PIMSourceGroup: View {
    @Environment(\.brevTheme) private var theme

    let source: PIMSource
    let model: PIMSourceSettingsModel

    @State private var isRemoving = false
    /// Offline changes that removing the source would delete, counted before the dialog opens.
    @State private var unsyncedChangeCount = 0

    private var row: PIMSourceRowPresentation { PIMSourceRowPresentation(source: source) }
    private var isBusy: Bool { model.pendingSourceID == source.id }

    var body: some View {
        SettingsGroup(title: row.displayName) {
            statusRow
                .confirmationDialog(
                    String(localized: "Remove source?", bundle: .module),
                    isPresented: $isRemoving
                ) {
                    Button(String(localized: "Remove, keep cached copy", bundle: .module)) {
                        Task { await model.remove(sourceID: source.id, deleteCachedContent: false) }
                    }
                    Button(String(localized: "Remove and delete cached data", bundle: .module), role: .destructive) {
                        Task { await model.remove(sourceID: source.id, deleteCachedContent: true) }
                    }
                    Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
                } message: {
                    Text(PIMSourceRemovalPresentation.message(for: source, unsyncedChangeCount: unsyncedChangeCount))
                }
            if row.canToggleSync {
                SettingsToggleRow(
                    title: PIMSourceRowPresentation.syncToggleTitle,
                    isOn: Binding(
                        get: { row.syncEnabled },
                        set: { isOn in Task { await model.setSyncEnabled(isOn, for: source.id) } }
                    ),
                    isEnabled: !isBusy
                )
                .accessibilityLabel(String(localized: "Background sync for \(row.displayName)", bundle: .module))
            }
            if model.canToggleWrite(sourceID: source.id) {
                SettingsToggleRow(
                    title: PIMSourceRowPresentation.editingToggleTitle,
                    isOn: Binding(
                        get: { model.isWriteEnabled(sourceID: source.id) },
                        set: { isOn in Task { await model.setWriteEnabled(isOn, for: source.id) } }
                    ),
                    isEnabled: !isBusy
                )
                .accessibilityLabel(String(localized: "Editing for \(row.displayName)", bundle: .module))
            }
            collectionRows
        }
    }

    // MARK: - State and actions

    private var statusRow: some View {
        HStack(spacing: BrevSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: SettingsLayout.symbolSpacing) {
                SettingsSymbol(symbolName: row.statusSymbolName, color: statusColor)
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text(verbatim: statusLine)
                        .settingsListTitle()
                        .foregroundStyle(theme.textPrimary.color)
                    if let detail = row.statusDetail {
                        Text(verbatim: detail)
                            .settingsListDetail()
                            .foregroundStyle(theme.warning.color)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if isBusy {
                ProgressView().controlSize(.small)
            }
            actionsMenu
        }
    }

    /// "Provider · Kind · Status", plus the cached item count when known.
    private var statusLine: String {
        var parts = [row.subtitle, row.statusTitle]
        if let count = model.eventCountsBySource[source.id] {
            parts.append(String(localized: "\(count) events cached", bundle: .module))
        }
        if let count = model.contactCountsBySource[source.id] {
            parts.append(String(localized: "\(count) contacts cached", bundle: .module))
        }
        return parts.joined(separator: " · ")
    }

    private var statusColor: BrevColor {
        switch source.status {
        case .ready: theme.success
        case .syncing, .connecting: theme.info
        case .disconnected: theme.textTertiary
        case .permissionLimited, .authenticationRequired: theme.warning
        case .failed: theme.danger
        }
    }

    private var actionsMenu: some View {
        Menu {
            if row.canSyncNow, model.canSyncNow(sourceID: source.id) {
                Button {
                    Task { await model.syncNow(sourceID: source.id) }
                } label: {
                    Label(
                        String(localized: "Sync Now", bundle: .module),
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                }
            }
            if row.canRefreshCollections, model.canManageCollections {
                Button {
                    Task { await model.refreshCollections(sourceID: source.id) }
                } label: {
                    Label(
                        String(localized: "Refresh Collections", bundle: .module),
                        systemImage: "arrow.clockwise"
                    )
                }
            }
            if row.canReconnect {
                // The model picks the mechanism — OAuth re-run for
                // token-backed sources, the credential sheet otherwise.
                Button {
                    Task { await model.reconnect(source.id) }
                } label: {
                    Label(row.reconnectTitle, systemImage: "arrow.triangle.2.circlepath")
                }
            }
            if row.canDisconnect {
                Button {
                    Task { await model.disconnect(sourceID: source.id) }
                } label: {
                    Label(String(localized: "Disconnect", bundle: .module), systemImage: "cable.connector")
                }
            }
            if row.canRemove {
                Divider()
                Button(role: .destructive) {
                    Task {
                        unsyncedChangeCount = await model.unsyncedChangeCount(for: [source.id])
                        isRemoving = true
                    }
                } label: {
                    Label(String(localized: "removeSource.menu", bundle: .module), systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(theme.textSecondary.color)
            #if os(iOS)
                .frame(minWidth: BrevHitTarget.minimum, minHeight: BrevHitTarget.minimum)
            #endif
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isBusy)
        .accessibilityLabel(String(localized: "Actions for \(row.displayName)", bundle: .module))
    }

    // MARK: - Calendars and lists

    /// Each collection the provider has, with a switch for whether it takes
    /// part in sync and browsing.
    @ViewBuilder
    private var collectionRows: some View {
        let collections = model.collectionsBySource[source.id] ?? []
        if !collections.isEmpty {
            ForEach(collections) { collectionRow($0) }
        } else if row.canRefreshCollections, model.canManageCollections {
            Text("No collections discovered yet.", bundle: .module)
                .settingsListDetail()
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private func collectionRow(_ collection: PIMCollection) -> some View {
        Toggle(isOn: Binding(
            get: { collection.isVisible },
            set: { isVisible in
                Task {
                    await model.setCollectionVisible(isVisible, collectionID: collection.id, sourceID: source.id)
                }
            }
        )) {
            HStack(spacing: SettingsLayout.symbolSpacing) {
                Circle()
                    .fill(collection.colorHex.map { BrevColor($0).color } ?? theme.textSecondary.color)
                    .frame(width: 8, height: 8)
                    .frame(width: SettingsLayout.symbolWidth)
                    .accessibilityHidden(true)
                #if os(iOS)
                SettingsRowLabel(title: collection.displayName, subtitle: note(on: collection) ?? "")
                #else
                Text(verbatim: collection.displayName)
                    .settingsListTitle()
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = note(on: collection) {
                    Text(verbatim: note)
                        .settingsListDetail()
                        .foregroundStyle(theme.textSecondary.color)
                }
                #endif
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .settingsSwitchStyle()
        .disabled(isBusy)
        .accessibilityLabel(String(localized: "Show \(collection.displayName)", bundle: .module))
    }

    private func note(on collection: PIMCollection) -> String? {
        let notes = [
            collection.isPrimary ? String(localized: "Primary", bundle: .module) : nil,
            collection.isReadOnly ? String(localized: "Read-only", bundle: .module) : nil
        ]
        .compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: ", ")
    }
}

// MARK: - Connect sheet

/// Form sheet for connecting a DAV source or re-entering credentials on
/// reconnect. Endpoint fields are hidden in reconnect mode — the endpoint
/// is already stored and only the credential changes.
struct PIMSourceConnectSheet: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    let title: String
    let submitTitle: String
    let showsEndpointFields: Bool
    let isSubmitting: Bool
    /// Latest connect/reconnect failure from the model, rendered inline
    /// after the first submit. Server-side failures (rejected credentials,
    /// TLS errors) must surface inside the sheet: the section's own error
    /// callout sits behind it and is unreachable on iOS.
    let connectError: String?
    /// True when the form is a page pushed on the Settings stack rather than
    /// a sheet: no own navigation stack and no Cancel button, the back button
    /// leaves. iPhone Settings pushes because a sheet nested in the Settings
    /// sheet makes SwiftUI dismiss the whole Settings sheet on iOS 27.
    let isPushed: Bool
    /// Returns true when the action succeeded and the sheet should close.
    let onSubmit: (PIMDAVConnectForm) async -> Bool

    private let hasPresetKind: Bool
    @State private var form: PIMDAVConnectForm
    @State private var didAttemptSubmit = false
    @State private var submission: Task<Void, Never>?

    init(
        title: String,
        submitTitle: String,
        showsEndpointFields: Bool,
        isSubmitting: Bool,
        connectError: String?,
        isPushed: Bool = false,
        initialForm: PIMDAVConnectForm? = nil,
        /// Seeds the post-submit state; only tests and previews pass true.
        didAttemptSubmit: Bool = false,
        onSubmit: @escaping (PIMDAVConnectForm) async -> Bool
    ) {
        self.title = title
        self.submitTitle = submitTitle
        self.showsEndpointFields = showsEndpointFields
        self.isSubmitting = isSubmitting
        self.connectError = connectError
        self.isPushed = isPushed
        self.onSubmit = onSubmit
        hasPresetKind = initialForm != nil
        _form = State(initialValue: initialForm ?? PIMDAVConnectForm())
        _didAttemptSubmit = State(initialValue: didAttemptSubmit)
    }

    #if os(macOS)
    var body: some View {
        BrevDialog(title, systemImage: "server.rack") {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                if didAttemptSubmit, let connectError {
                    BrevInlineStatus(message: connectError, tone: .danger, lineLimit: nil)
                }
                ForEach(visibleIssues, id: \.self) { issue in
                    BrevInlineStatus(message: issue.message, tone: .warning, lineLimit: nil)
                }
                if showsEndpointFields {
                    if !hasPresetKind {
                        BrevFormField(String(localized: "form.type", bundle: .module)) {
                            kindPicker.labelsHidden()
                        }
                    }
                    BrevFormField(String(localized: "Server", bundle: .module), note: endpointFooter) {
                        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                            endpointPicker.labelsHidden().fixedSize()
                            BrevTextField(
                                form.endpointMode == .discover
                                    ? String(localized: "Email address", bundle: .module)
                                    : String(localized: "Server URL", bundle: .module),
                                text: $form.address
                            )
                            .autocorrectionDisabled()
                        }
                    }
                }
                BrevFormField(
                    String(localized: "Sign in", bundle: .module),
                    note: String(
                        localized: "Credentials are stored in Keychain and used only for this source.",
                        bundle: .module
                    )
                ) {
                    VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                        credentialPicker.labelsHidden().fixedSize()
                        switch form.credentialMode {
                        case .appPassword:
                            BrevTextField(
                                String(localized: "Username (usually your email address)", bundle: .module),
                                text: $form.username
                            )
                            .textContentType(.username)
                            .autocorrectionDisabled()
                            .accessibilityLabel(Text("Username", bundle: .module))
                            BrevTextField(
                                String(localized: "App-specific password", bundle: .module),
                                text: $form.password,
                                isSecure: true
                            )
                        case .bearerToken:
                            BrevTextField(
                                String(localized: "Access token", bundle: .module),
                                text: $form.bearerToken,
                                isSecure: true
                            )
                        }
                    }
                }
                if showsEndpointFields {
                    BrevFormField(String(localized: "Display name", bundle: .module)) {
                        BrevTextField(
                            String(localized: "Shown in the source list", bundle: .module),
                            text: $form.displayName
                        )
                    }
                    BrevFormField(
                        String(localized: "Access", bundle: .module),
                        note: PIMSourceSetupCopy.editingConsent + "\n\n" + PIMSourceSetupCopy.syncConsent
                    ) {
                        Toggle(PIMSourceRowPresentation.editingToggleTitle, isOn: $form.allowEditing)
                    }
                }
            }
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: submitTitle,
                canConfirm: canSubmit,
                onCancel: { dismiss() },
                onConfirm: submit
            )
        }
        .frame(
            minWidth: 460,
            idealWidth: 500,
            minHeight: showsEndpointFields ? 480 : 300,
            idealHeight: showsEndpointFields ? 600 : 320
        )
        .onDisappear { submission?.cancel() }
    }
    #else
    var body: some View {
        if isPushed {
            formContent
        } else {
            NavigationStack { formContent }
        }
    }

    private var formContent: some View {
        SwiftUI.Form(content: {
            issueCallouts
            if showsEndpointFields {
                Section {
                    if !hasPresetKind { kindPicker }
                    Toggle(PIMSourceRowPresentation.editingToggleTitle, isOn: $form.allowEditing)
                    Text(verbatim: PIMSourceSetupCopy.editingConsent)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: PIMSourceSetupCopy.syncConsent)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("Source", bundle: .module)
                }
                Section(
                    header: Text(String(localized: "Server", bundle: .module)),
                    footer: Text(endpointFooter)
                ) {
                    endpointFields
                }
            }
            Section(
                header: Text(String(localized: "Sign in", bundle: .module)),
                footer: Text(
                    String(
                        localized: "Credentials are stored in Keychain and used only for this source.",
                        bundle: .module
                    )
                )
            ) {
                credentialFields
            }
            if showsEndpointFields {
                Section(String(localized: "Display name", bundle: .module)) {
                    displayNameField
                }
            }
        })
        .navigationTitle(title)
        .onDisappear { submission?.cancel() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module)) {
                        dismiss()
                    }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(submitTitle, action: submit)
                    .disabled(!canSubmit)
            }
        }
    }
    #endif

    private func submit() {
        didAttemptSubmit = true
        submission = Task {
            defer { submission = nil }
            if await onSubmit(form), !Task.isCancelled {
                dismiss()
            }
        }
    }

    private var canSubmit: Bool {
        guard !isSubmitting, submission == nil else { return false }
        return showsEndpointFields ? form.isValid : form.resolvedCredential() != nil
    }

    // MARK: - Sections

    private var kindPicker: some View {
        Picker(String(localized: "form.type", bundle: .module), selection: $form.kind) {
            Text(String(localized: "Calendar (CalDAV)", bundle: .module))
                .tag(PIMDAVConnectForm.SourceKind.calendar)
            Text(String(localized: "Contacts (CardDAV)", bundle: .module))
                .tag(PIMDAVConnectForm.SourceKind.contacts)
            Text(String(localized: "Tasks (CalDAV)", bundle: .module))
                .tag(PIMDAVConnectForm.SourceKind.tasks)
        }
        #if os(macOS)
        .pickerStyle(.segmented)
        #endif
    }

    private var endpointFooter: String {
        form.endpointMode == .discover
            ? String(localized: "Brev discovers the DAV server from the address domain.", bundle: .module)
            : String(localized: "HTTPS is required. HTTP is allowed only for local development servers.", bundle: .module)
    }

    private var endpointPicker: some View {
        Picker(
            String(localized: "Find the server", bundle: .module),
            selection: $form.endpointMode
        ) {
            Text(String(localized: "Discover by email", bundle: .module))
                .tag(PIMDAVConnectForm.EndpointMode.discover)
            Text(String(localized: "Manual server URL", bundle: .module))
                .tag(PIMDAVConnectForm.EndpointMode.manual)
        }
    }

    #if os(iOS)
    private var addressField: some View {
        TextField(
            form.endpointMode == .discover
                ? String(localized: "Email address", bundle: .module)
                : String(localized: "Server URL", bundle: .module),
            text: $form.address
        )
        .keyboardType(form.endpointMode == .discover ? .emailAddress : .URL)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }
    #endif

    private var credentialPicker: some View {
        Picker(
            String(localized: "Sign in with", bundle: .module),
            selection: $form.credentialMode
        ) {
            Text(String(localized: "App password", bundle: .module))
                .tag(PIMDAVConnectForm.CredentialMode.appPassword)
            Text(String(localized: "Access token", bundle: .module))
                .tag(PIMDAVConnectForm.CredentialMode.bearerToken)
        }
    }

    #if os(iOS)
    @ViewBuilder
    private var endpointFields: some View {
        endpointPicker
        addressField
    }

    @ViewBuilder
    private var credentialFields: some View {
        Group {
            credentialPicker

            switch form.credentialMode {
            case .appPassword:
                TextField(
                    text: $form.username,
                    prompt: Text(
                        String(localized: "Username (usually your email address)", bundle: .module)
                    )
                ) {
                    Label(String(localized: "Username", bundle: .module), systemImage: "person")
                }
                .textContentType(.username)
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
                    .autocorrectionDisabled()

                SecureField(
                    String(localized: "App-specific password", bundle: .module),
                    text: $form.password
                )
            case .bearerToken:
                SecureField(
                    String(localized: "Access token", bundle: .module),
                    text: $form.bearerToken
                )
            }
        }
    }

    private var displayNameField: some View {
        TextField(
            String(localized: "Shown in the source list", bundle: .module),
            text: $form.displayName
        )
    }

    @ViewBuilder
    private var issueCallouts: some View {
        let issues = visibleIssues
        let submissionError = didAttemptSubmit ? connectError : nil
        if submissionError != nil || !issues.isEmpty {
            Section {
                if let submissionError {
                    SettingsInfoCallout(
                        symbolName: "exclamationmark.triangle",
                        message: submissionError,
                        tone: .warning
                    )
                }
                ForEach(issues, id: \.self) { issue in
                    SettingsInfoCallout(
                        symbolName: "exclamationmark.triangle",
                        message: issue.message,
                        tone: .warning
                    )
                }
            }
        }
    }

    #endif

    private var visibleIssues: [PIMDAVConnectForm.Issue] {
        // A preset account already supplies an address. Show validation as
        // soon as a credential is entered, even if Connect is still disabled.
        guard didAttemptSubmit || (hasPresetKind ? !form.password.isEmpty || !form.bearerToken.isEmpty : hasAnyInput)
        else { return [] }
        return showsEndpointFields
            ? form.issues
            : form.issues.filter {
                $0 == .usernameRequired || $0 == .passwordRequired || $0 == .tokenRequired
            }
    }

    private var hasAnyInput: Bool {
        [
            form.address,
            form.username,
            form.password,
            form.bearerToken,
            form.displayName
        ]
        .contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
