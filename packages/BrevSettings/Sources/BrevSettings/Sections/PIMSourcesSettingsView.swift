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
    /// Heading above the source's collection list, named for its kind.
    let collectionsTitle: String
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
        collectionsTitle = switch source.kind {
        case .calendar: String(localized: "Calendars", bundle: .module)
        case .contacts: String(localized: "Contact groups", bundle: .module)
        case .tasks: String(localized: "Task lists", bundle: .module)
        }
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
        let kindTitle = switch kind {
        case .calendar: String(localized: "Calendar", bundle: .module)
        case .contacts: String(localized: "Contacts", bundle: .module)
        case .tasks: String(localized: "Tasks", bundle: .module)
        }
        return providerTitle + " · " + kindTitle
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

// MARK: - Sources group

/// The connected-source list for calendars, contacts and tasks.
///
/// Rows report state through the shared presenter and offer the lifecycle
/// actions valid for that state: sync opt-in, disconnect, reconnect, and
/// removal with the ADR-0072 two-step cache choice. Google enablement is
/// listed as "Not available yet" until feature-triggered reauthorization
/// ships — never labeled ready.
struct PIMSourcesSettingsView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    let model: PIMSourceSettingsModel
    /// Google mail accounts eligible for feature enablement. Empty in
    /// previews and sessions without a Google account.
    let googleAccounts: [BrevAccount]

    @State private var isShowingConnectSheet = false
    @State private var removalCandidate: PIMSource?
    /// Offline changes that removing `removalCandidate` would delete,
    /// loaded before the dialog opens.
    @State private var removalUnsyncedChangeCount = 0
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// iPhone Settings is a stack inside a sheet; the forms push there
    /// instead of nesting a second sheet (see `PIMSourceConnectSheet`).
    private var pushesForms: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }

    private var groupTitle: String {
        #if os(iOS)
        if horizontalSizeClass == .compact { return SettingsSection.calendarContacts.title }
        #endif
        return String(localized: "Sources", bundle: .module)
    }

    var body: some View {
        SettingsGroup(
            title: groupTitle,
            subtitle: String(
                localized: "Connect calendars, contacts and task lists from Google or DAV.",
                bundle: .module
            ),
            symbolName: "person.crop.rectangle.stack"
        ) {
            SettingsRowStack(spacing: BrevSpacing.sm) {
                if let lastError = model.lastError {
                    SettingsInfoCallout(
                        symbolName: "exclamationmark.triangle",
                        message: lastError,
                        tone: .warning
                    )
                }

                if model.sources.isEmpty, !model.isLoading {
                    Text(String(localized: "No sources connected yet.", bundle: .module))
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }

                ForEach(Array(model.sources.enumerated()), id: \.element.id) { index, source in
                    sourceRow(PIMSourceRowPresentation(source: source))
                        .sheet(item: reconnectSheetBinding(for: source)) { source in
                            reconnectForm(source, isPushed: false)
                        }
                        .confirmationDialog(
                            String(localized: "Remove source?", bundle: .module),
                            isPresented: removalBinding(for: source)
                        ) {
                            removalButtons(for: source)
                        } message: {
                            Text(PIMSourceRemovalPresentation.message(
                                for: source,
                                unsyncedChangeCount: removalUnsyncedChangeCount
                            ))
                        }
                    // An iOS Form already separates rows; a Divider there
                    // becomes an empty row of its own.
                    #if os(macOS)
                    if index < model.sources.count - 1 {
                        Divider()
                    }
                    #endif
                }

                HStack(spacing: BrevSpacing.sm) {
                    SettingsButton(
                        String(localized: "Add DAV Source…", bundle: .module),
                        systemImage: "plus"
                    ) {
                        isShowingConnectSheet = true
                    }
                    .accessibilityHint(String(
                        localized: "Connect a CalDAV or CardDAV source",
                        bundle: .module
                    ))
                }
                .padding(.top, BrevSpacing.xxs)
                // Forms hang off this row, not the whole group: a destination
                // on the group changes how its rows lay out, and a sheet there
                // closes Settings (see `SettingsGroup`).
                .navigationDestination(isPresented: connectBinding(pushed: true)) {
                    connectForm(isPushed: true)
                }
                .navigationDestination(item: pushedReconnectBinding) { source in
                    reconnectForm(source, isPushed: true)
                }
                .sheet(isPresented: connectBinding(pushed: false)) {
                    connectForm(isPushed: false)
                }

                googleRows
            }
        }
    }

    private func connectBinding(pushed: Bool) -> Binding<Bool> {
        Binding(
            get: { isShowingConnectSheet && pushesForms == pushed },
            set: { isShowingConnectSheet = $0 }
        )
    }

    private var pushedReconnectBinding: Binding<PIMSource?> {
        Binding(
            get: { pushesForms ? model.credentialSheetSource : nil },
            set: { model.credentialSheetSource = $0 }
        )
    }

    /// The source to reconnect in a sheet, for the row of that source only.
    private func reconnectSheetBinding(for source: PIMSource) -> Binding<PIMSource?> {
        Binding(
            get: { !pushesForms && model.credentialSheetSource?.id == source.id ? model.credentialSheetSource : nil },
            set: { model.credentialSheetSource = $0 }
        )
    }

    private func connectForm(isPushed: Bool) -> some View {
        PIMSourceConnectSheet(
            title: PIMSourceSetupCopy.davTitle,
            submitTitle: PIMSourceSetupCopy.connectAndSync,
            showsEndpointFields: true,
            isSubmitting: model.isConnecting,
            connectError: model.lastError,
            isPushed: isPushed
        ) { form in
            await model.connectDAV(form)
        }
    }

    private func reconnectForm(_ source: PIMSource, isPushed: Bool) -> some View {
        PIMSourceConnectSheet(
            title: String(localized: "Reconnect Source", bundle: .module),
            submitTitle: String(localized: "reconnect.action", bundle: .module),
            showsEndpointFields: false,
            isSubmitting: model.pendingSourceID == source.id,
            connectError: model.lastError,
            isPushed: isPushed
        ) { form in
            await model.reconnect(sourceID: source.id, form: form)
        }
    }

    @ViewBuilder
    private func removalButtons(for source: PIMSource) -> some View {
        Button(String(localized: "Remove, keep cached copy", bundle: .module)) {
            Task { await model.remove(sourceID: source.id, deleteCachedContent: false) }
        }
        Button(String(localized: "Remove and delete cached data", bundle: .module), role: .destructive) {
            Task { await model.remove(sourceID: source.id, deleteCachedContent: true) }
        }
        Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
    }

    /// Asks in the row of the source being removed only.
    private func removalBinding(for source: PIMSource) -> Binding<Bool> {
        Binding(
            get: { removalCandidate?.id == source.id },
            set: { isPresented in
                if !isPresented {
                    removalCandidate = nil
                }
            }
        )
    }

    // MARK: - Rows

    private func sourceRow(_ row: PIMSourceRowPresentation) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            HStack(alignment: .top, spacing: BrevSpacing.sm) {
                #if os(macOS)
                SettingsSymbol(symbolName: row.statusSymbolName, color: statusColor(for: row))
                #else
                Image(systemName: row.statusSymbolName)
                    .resizable()
                    .symbolRenderingMode(.hierarchical)
                    .scaledToFit()
                    .foregroundStyle(statusColor(for: row).color)
                    .frame(width: Self.statusGlyphWidth, height: Self.statusGlyphWidth)
                    .accessibilityHidden(true)
                #endif
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text(row.displayName)
                        .settingsListTitle()
                        .foregroundStyle(theme.textPrimary.color)
                    Text(statusLine(for: row))
                        .settingsListDetail()
                        .foregroundStyle(theme.textSecondary.color)
                    if let detail = row.statusDetail {
                        Text(detail)
                            .settingsListDetail()
                            .foregroundStyle(theme.warning.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: BrevSpacing.sm)
                if model.pendingSourceID == row.id {
                    ProgressView()
                        .controlSize(.small)
                }
                sourceMenu(row)
            }
            // Give large text the full row width while keeping every switch aligned.
            VStack(alignment: .leading, spacing: Self.controlSpacing) {
                sourceSyncToggle(row)
                sourceEditingToggle(row)
                collectionList(for: row)
            }
            .padding(.leading, typeSize.isAccessibilitySize ? 0 : Self.statusGlyphWidth + BrevSpacing.sm)
        }
        .padding(.vertical, BrevSpacing.xxs)
    }

    /// iOS switches are taller than a footnote line, so they need more air
    /// than macOS small switches to avoid touching.
    #if os(iOS)
    private static let statusGlyphWidth: CGFloat = 18
    private static let controlSpacing = BrevSpacing.md
    #else
    private static let statusGlyphWidth = SettingsLayout.symbolWidth
    private static let controlSpacing = BrevSpacing.xs
    #endif

    /// "Provider · Kind · Status", plus the cached item count when known,
    /// so the count does not float as its own line under the list.
    private func statusLine(for row: PIMSourceRowPresentation) -> String {
        var parts = [row.subtitle, row.statusTitle]
        if let count = model.eventCountsBySource[row.id] {
            parts.append(String(localized: "\(count) events cached", bundle: .module))
        }
        if let count = model.contactCountsBySource[row.id] {
            parts.append(String(localized: "\(count) contacts cached", bundle: .module))
        }
        return parts.joined(separator: " · ")
    }

    /// A full-width switch row: label leading, switch trailing. A macOS
    /// switch otherwise hugs its label and lands at a different x per row.
    private func settingsSwitch(
        _ title: String,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .brevFont(.footnote)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .settingsSwitchStyle()
    }

    @ViewBuilder
    private func sourceSyncToggle(
        _ row: PIMSourceRowPresentation
    ) -> some View {
        if row.canToggleSync {
            settingsSwitch(
                PIMSourceRowPresentation.syncToggleTitle,
                isOn: syncBinding(for: row.id, enabled: row.syncEnabled)
            )
            .accessibilityLabel(String(
                localized: "Background sync for \(row.displayName)",
                bundle: .module
            ))
            .disabled(model.pendingSourceID == row.id)
        }
    }

    @ViewBuilder
    private func sourceEditingToggle(
        _ row: PIMSourceRowPresentation
    ) -> some View {
        if model.canToggleWrite(sourceID: row.id) {
            settingsSwitch(
                PIMSourceRowPresentation.editingToggleTitle,
                isOn: writeBinding(for: row.id)
            )
            .accessibilityLabel(String(
                localized: "Editing for \(row.displayName)",
                bundle: .module
            ))
            .disabled(model.pendingSourceID == row.id)
        }
    }

    /// The discovered collections under a source row. Each toggles
    /// whether it participates in sync and browsing; provider colors show
    /// as the leading dot via the theme hex parser.
    @ViewBuilder
    private func collectionList(
        for row: PIMSourceRowPresentation
    ) -> some View {
        let collections = model.collectionsBySource[row.id] ?? []
        if !collections.isEmpty {
            VStack(alignment: .leading, spacing: Self.controlSpacing) {
                Text(row.collectionsTitle)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityAddTraits(.isHeader)
                ForEach(collections) { collection in
                    collectionRow(collection, sourceID: row.id)
                }
            }
            .padding(.top, BrevSpacing.xs)
        } else if row.canRefreshCollections, model.canManageCollections {
            Text(String(
                localized: "No collections discovered yet.",
                bundle: .module
            ))
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)
            .padding(.top, BrevSpacing.xxs)
        }
    }

    private func collectionRow(
        _ collection: PIMCollection,
        sourceID: PIMSource.ID
    ) -> some View {
        HStack(spacing: BrevSpacing.xs) {
            Circle()
                .fill(collectionColor(for: collection))
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            let labels = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.xxs))
                : AnyLayout(HStackLayout(spacing: BrevSpacing.xs))
            labels {
                Text(collection.displayName)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .truncationMode(.middle)
                    .help(collection.displayName)
                if collection.isPrimary {
                    Text(String(localized: "Primary", bundle: .module))
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if collection.isReadOnly {
                Image(systemName: "lock")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityLabel(String(
                        localized: "Read-only",
                        bundle: .module
                    ))
            }
            Spacer(minLength: BrevSpacing.xs)
            SettingsSwitch(
                label: String(localized: "Show \(collection.displayName)", bundle: .module),
                isOn: collectionVisibilityBinding(
                    for: collection,
                    sourceID: sourceID
                )
            )
            .disabled(model.pendingSourceID == sourceID)
        }
    }

    private func collectionColor(for collection: PIMCollection) -> Color {
        guard let hex = collection.colorHex else {
            return theme.textSecondary.color
        }
        return BrevColor(hex).color
    }

    private func collectionVisibilityBinding(
        for collection: PIMCollection,
        sourceID: PIMSource.ID
    ) -> Binding<Bool> {
        Binding(
            get: { collection.isVisible },
            set: { isVisible in
                Task {
                    await model.setCollectionVisible(
                        isVisible,
                        collectionID: collection.id,
                        sourceID: sourceID
                    )
                }
            }
        )
    }

    private func sourceMenu(_ row: PIMSourceRowPresentation) -> some View {
        Menu {
            if row.canSyncNow, model.canSyncNow(sourceID: row.id) {
                Button {
                    Task { await model.syncNow(sourceID: row.id) }
                } label: {
                    Label(
                        String(localized: "Sync Now", bundle: .module),
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                }
            }
            if row.canRefreshCollections, model.canManageCollections {
                Button {
                    Task { await model.refreshCollections(sourceID: row.id) }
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
                    Task { await model.reconnect(row.id) }
                } label: {
                    Label(row.reconnectTitle, systemImage: "arrow.triangle.2.circlepath")
                }
            }
            if row.canDisconnect {
                Button {
                    Task { await model.disconnect(sourceID: row.id) }
                } label: {
                    Label(String(localized: "Disconnect", bundle: .module), systemImage: "cable.connector")
                }
            }
            if row.canRemove {
                Divider()
                Button(role: .destructive) {
                    if let source = model.sources.first(where: { $0.id == row.id }) {
                        Task {
                            removalUnsyncedChangeCount = await model.unsyncedChangeCount(for: [source.id])
                            removalCandidate = source
                        }
                    }
                } label: {
                    Label(String(localized: "removeSource.menu", bundle: .module), systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(theme.textSecondary.color)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.pendingSourceID == row.id)
    }

    /// Offer setup only where a connected account can request the additional scope.
    @ViewBuilder
    private var googleRows: some View {
        if model.canEnableGoogleFeatures, !googleAccounts.isEmpty {
            ForEach(googleAccounts) { account in
                googleAccountRow(account)
            }
        } else {
            googlePlaceholderRow
        }
    }

    private func googleAccountRow(_ account: BrevAccount) -> some View {
        let enabledKinds = Set(
            model.sources
                .filter { $0.provider == .google && $0.linkedAccountID == account.id }
                .map(\.kind)
        )
        let missingKinds = PIMSourceKind.allCases.filter { !enabledKinds.contains($0) }
        return Group {
            if missingKinds.isEmpty {
                EmptyView()
            } else {
                HStack(alignment: .top, spacing: BrevSpacing.sm) {
                    Image(systemName: "g.circle")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                        Text(account.emailAddress)
                            .brevFont(.subheadline)
                            .foregroundStyle(theme.textPrimary.color)
                        Text(String(localized: "Google", bundle: .module))
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                        Text(verbatim: PIMSourceSetupCopy.syncConsent)
                            .brevFont(.callout)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                        SettingsButtonRow {
                            ForEach(missingKinds, id: \.self) { kind in
                                PIMGoogleConnectionButton(kind: kind, connect: { editing in
                                    Task {
                                        await model.enableGoogleFeature(
                                            accountID: account.id,
                                            kind: kind,
                                            allowEditing: editing
                                        )
                                    }
                                }) { action in
                                    SettingsButton(googleKindButtonTitle(kind), action: action)
                                }
                                .disabled(model.pendingGoogleAccountID != nil || model.isLoading)
                            }
                            if model.pendingGoogleAccountID == account.id {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                        .padding(.top, BrevSpacing.xxs)
                    }
                }
                .padding(.vertical, BrevSpacing.xxs)
            }
        }
    }

    private func googleKindButtonTitle(_ kind: PIMSourceKind) -> String {
        switch kind {
        case .calendar:
            return String(localized: "Enable Calendar", bundle: .module)
        case .contacts:
            return String(localized: "Enable Contacts", bundle: .module)
        case .tasks:
            return String(localized: "Enable Tasks", bundle: .module)
        }
    }

    /// Distinguish a missing account from an unavailable authorization flow.
    private var googlePlaceholderRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: SettingsLayout.symbolSpacing) {
            SettingsSymbol(symbolName: "g.circle", color: theme.textTertiary)
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(String(localized: "Google Calendar, Contacts & Tasks", bundle: .module))
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text(googleAccounts.isEmpty
                    ? String(localized: "Add a Google account to choose which services to sync.", bundle: .module)
                    : String(localized: "Not available yet", bundle: .module))
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, BrevSpacing.xxs)
    }

    private func syncBinding(for sourceID: PIMSource.ID, enabled: Bool) -> Binding<Bool> {
        Binding(
            get: { enabled },
            set: { newValue in
                Task { await model.setSyncEnabled(newValue, for: sourceID) }
            }
        )
    }

    private func writeBinding(for sourceID: PIMSource.ID) -> Binding<Bool> {
        Binding(
            get: { model.isWriteEnabled(sourceID: sourceID) },
            set: { newValue in
                Task { await model.setWriteEnabled(newValue, for: sourceID) }
            }
        )
    }

    private func statusColor(for row: PIMSourceRowPresentation) -> BrevColor {
        guard let source = model.sources.first(where: { $0.id == row.id }) else {
            return theme.textTertiary
        }
        return switch source.status {
        case .ready: theme.success
        case .syncing, .connecting: theme.info
        case .disconnected: theme.textTertiary
        case .permissionLimited, .authenticationRequired: theme.warning
        case .failed: theme.danger
        }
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
