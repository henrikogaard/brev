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

// MARK: - Presentation

extension PIMSourceKind {
    /// The service's name on an account.
    var serviceTitle: String {
        switch self {
        case .calendar: String(localized: "Calendar", bundle: .module)
        case .contacts: String(localized: "Contacts", bundle: .module)
        case .tasks: String(localized: "Tasks", bundle: .module)
        }
    }

    /// The service's symbol, the same as in the workspace dock.
    var serviceSymbolName: String {
        switch self {
        case .calendar: "calendar"
        case .contacts: "person.crop.circle"
        case .tasks: "checklist"
        }
    }

    /// Heading above the calendars, groups or lists the service holds.
    var collectionsTitle: String {
        switch self {
        case .calendar: String(localized: "Calendars", bundle: .module)
        case .contacts: String(localized: "Contact groups", bundle: .module)
        case .tasks: String(localized: "Task lists", bundle: .module)
        }
    }
}

/// What Settings says about a connected service: its state in plain words and
/// the actions that state allows. Decided here so that no view interprets the
/// connection itself (ADR-0072).
struct PIMServicePresentation: Sendable, Hashable {
    /// The state in a word or two, for example “On” or “Sign in again”.
    let state: String
    /// Whether the service waits for the user before it works again.
    let needsAttention: Bool
    /// What went wrong, when the service says so.
    let detail: String?
    let canToggleSync: Bool
    let canSignInAgain: Bool
    let canSyncNow: Bool
    let canRemove: Bool

    init(source: PIMSource) {
        let status = PIMSourceStatusPresenter.presentation(for: source.status)
        let connected: Set<PIMSourceStatus> = [.ready, .syncing, .permissionLimited]
        state = switch source.status {
        case .ready where source.syncEnabled: String(localized: "service.on", bundle: .module)
        case .ready: String(localized: "Paused", bundle: .module)
        default: status.title
        }
        needsAttention = status.isActionable
        detail = source.statusDetail
        canToggleSync = connected.contains(source.status) || (source.status == .failed && source.syncEnabled)
        canSignInAgain = [.disconnected, .authenticationRequired, .failed].contains(source.status)
        canSyncNow = connected.contains(source.status) || source.status == .failed
        canRemove = source.status != .connecting
    }
}

/// One row in an account's list of services.
struct AccountServiceItem: Identifiable, Hashable {
    /// How a service that is not there yet gets connected.
    enum Connection: Hashable {
        /// Google grants the service to the account that is already signed in.
        case google
        /// The provider's calendar or contacts server needs its own sign-in.
        case server
    }

    let kind: PIMSourceKind
    /// `nil` until the service is connected.
    let source: PIMSource?
    let connection: Connection?

    /// Follows the kind, not the source, so the row stays the same row, and its
    /// open page stays open, while the service is being connected.
    var id: String { kind.rawValue }

    /// The services an account has or can get, in a fixed order. A provider
    /// without a way to connect one shows only what is already there.
    static func items(
        for account: BrevAccount,
        sources: [PIMSource],
        supportedKinds: [PIMSourceKind],
        canConnectGoogle: Bool
    ) -> [AccountServiceItem] {
        let connection: Connection? = switch account.backendIdentifier {
        case BrevAccount.gmailAPIBackendIdentifier: canConnectGoogle ? .google : nil
        case BrevAccount.imapSMTPBackendIdentifier, BrevAccount.jmapBackendIdentifier: .server
        default: nil
        }
        return PIMSourceKind.allCases.compactMap { kind in
            let source = sources.first { $0.linkedAccountID == account.id && $0.kind == kind }
            guard source != nil || (connection != nil && supportedKinds.contains(kind)) else { return nil }
            return AccountServiceItem(kind: kind, source: source, connection: source == nil ? connection : nil)
        }
    }

    /// Connected servers that belong to no mail account in the list.
    static func otherSources(_ sources: [PIMSource], accounts: [BrevAccount]) -> [PIMSource] {
        let accountIDs = Set(accounts.map(\.id))
        return sources.filter { source in source.linkedAccountID.map { !accountIDs.contains($0) } ?? true }
    }
}

extension PIMSourceSettingsModel {
    /// The calendar, contacts and tasks rows of one mail account.
    func services(for account: BrevAccount) -> [AccountServiceItem] {
        AccountServiceItem.items(
            for: account,
            sources: sources,
            supportedKinds: supportedSyncKinds,
            canConnectGoogle: canEnableGoogleFeatures
        )
    }
}

// MARK: - Connecting

/// A calendar, contacts or tasks service someone wants to connect.
struct PIMServiceRequest: Hashable, Identifiable {
    /// The mail account it belongs to. `nil` for a server of its own.
    var account: BrevAccount?
    /// What it holds. `nil` lets the form ask.
    var kind: PIMSourceKind?
    var connection = AccountServiceItem.Connection.server

    var id: Self { self }
}

/// What a page with services knows about the one being connected.
struct PIMServiceConnecting {
    /// The open question or form.
    var request: PIMServiceRequest?
    /// The service it is about, also after the answer, while Brev signs in and
    /// syncs for the first time.
    private var kind: PIMSourceKind?

    mutating func start(_ request: PIMServiceRequest) {
        self.request = request
        kind = request.kind
    }

    @MainActor
    func isRunning(_ kind: PIMSourceKind, in model: PIMSourceSettingsModel) -> Bool {
        self.kind == kind && model.isBusyConnecting
    }
}

extension View {
    /// Asks what connecting a service needs: how much Google may share, or a
    /// server and a password. Attach it to a page and set `request` to start.
    func connectsPIMServices(_ request: Binding<PIMServiceRequest?>, with model: PIMSourceSettingsModel) -> some View {
        modifier(PIMServiceConnector(request: request, model: model))
    }

    /// Loads the calendars, contacts and tasks a page shows and keeps them current.
    func loadsPIMSources(_ model: PIMSourceSettingsModel?) -> some View {
        task { await model?.load() }
            .task { await model?.observeSourceChanges() }
    }
}

private struct PIMServiceConnector: ViewModifier {
    @Binding var request: PIMServiceRequest?
    let model: PIMSourceSettingsModel

    func body(content: Content) -> some View {
        content
            .settingsForm(item: request(through: .server)) { request, isPushed in
                PIMServerConnectForm(account: request.account, kind: request.kind, model: model, isPushed: isPushed)
            }
            .alert(
                googleQuestion,
                isPresented: Binding(get: { request?.connection == .google }, set: { if !$0 { request = nil } }),
                presenting: request
            ) { request in
                Button(String(localized: "Connect with Editing", bundle: .module)) { connectGoogle(request, editing: true) }
                    .keyboardShortcut(.defaultAction)
                Button(String(localized: "Connect Read-Only", bundle: .module)) { connectGoogle(request, editing: false) }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: { _ in
                Text(verbatim: PIMSourceSetupCopy.editingConsent)
            }
    }

    private func request(through connection: AccountServiceItem.Connection) -> Binding<PIMServiceRequest?> {
        Binding(get: { request?.connection == connection ? request : nil }, set: { request = $0 })
    }

    private func connectGoogle(_ request: PIMServiceRequest, editing: Bool) {
        guard let account = request.account, let kind = request.kind else { return }
        Task { await model.enableGoogleFeature(accountID: account.id, kind: kind, allowEditing: editing) }
    }

    private var googleQuestion: String {
        switch request?.kind {
        case .calendar, nil: String(localized: "Connect Google Calendar?", bundle: .module)
        case .contacts: String(localized: "Connect Google Contacts?", bundle: .module)
        case .tasks: String(localized: "Connect Google Tasks?", bundle: .module)
        }
    }
}

// MARK: - Rows in Settings

/// One service on an account's page: the way to the service's own page, or the
/// button that connects it.
struct AccountServiceRow: View {
    @Environment(\.brevTheme) private var theme
    let account: BrevAccount
    let item: AccountServiceItem
    let model: PIMSourceSettingsModel
    @Binding var connecting: PIMServiceConnecting

    var body: some View {
        if let source = item.source {
            PIMServiceRow(title: item.kind.serviceTitle, source: source)
        } else if let connection = item.connection {
            let start = {
                connecting.start(PIMServiceRequest(account: account, kind: item.kind, connection: connection))
            }
            #if os(macOS)
            HStack(spacing: BrevSpacing.sm) {
                SettingsRowLabel(title: item.kind.serviceTitle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isConnecting { ProgressView().controlSize(.small) }
                SettingsButton(title, action: start)
                    .accessibilityLabel(String(localized: "Connect \(item.kind.serviceTitle)", bundle: .module))
            }
            .disabled(model.isBusyConnecting)
            #else
            Button(action: start) {
                HStack(spacing: BrevSpacing.sm) {
                    SettingsRowLabel(title: item.kind.serviceTitle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: title)
                        .brevFont(.body)
                        .foregroundStyle((model.isBusyConnecting ? theme.textSecondary : theme.semanticAccent).color)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isBusyConnecting)
            #endif
        }
    }

    private var isConnecting: Bool { connecting.isRunning(item.kind, in: model) }

    private var title: String {
        isConnecting ? String(localized: "Connecting…", bundle: .module) : String(localized: "Connect", bundle: .module)
    }
}

/// A connected service and its state. Opens the service's own page.
struct PIMServiceRow: View {
    let title: String
    var subtitle = ""
    let source: PIMSource

    var body: some View {
        let service = PIMServicePresentation(source: source)
        SettingsNavigationRow(
            title, subtitle: subtitle, value: service.state, needsAttention: service.needsAttention,
            to: .service(source.id)
        )
    }
}

// MARK: - Setup

/// The services of an account that was just added, for the last step of account
/// setup. Nothing connects until a row is chosen. What is connected here has a
/// page of its own in Settings.
public struct AccountServicesList: View {
    @Environment(\.brevTheme) private var theme
    @State private var connecting = PIMServiceConnecting()

    private let account: BrevAccount
    private let model: PIMSourceSettingsModel

    /// Creates the list from the account and its session's services.
    public init(account: BrevAccount, model: PIMSourceSettingsModel) {
        self.account = account
        self.model = model
    }

    public var body: some View {
        let services = model.services(for: account)
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            if let error = model.lastError, connecting.request == nil {
                BrevInlineStatus(message: error, tone: .warning, onDismiss: { model.dismissError() }, lineLimit: nil)
            }
            VStack(spacing: 0) {
                ForEach(services) { item in
                    if item.id != services.first?.id { BrevDivider() }
                    row(item)
                }
            }
            .padding(.horizontal, BrevSpacing.md)
            .brevQuietSurface(cornerRadius: BrevRadius.lg)
            Text(verbatim: PIMSourceSetupCopy.syncConsent)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .connectsPIMServices($connecting.request, with: model)
        .task { if model.sources.isEmpty { await model.load() } }
    }

    @ViewBuilder
    private func row(_ item: AccountServiceItem) -> some View {
        if let source = item.source, source.status == .failed {
            AccountServiceSetupRow(
                kind: item.kind,
                state: .failed(PIMServicePresentation(source: source), isBusy: model.pendingSourceID == source.id)
            ) {
                Task { await model.refreshAndSync(sourceID: source.id) }
            }
            .disabled(model.pendingSourceID != nil || model.isBusyConnecting)
        } else if let source = item.source {
            AccountServiceSetupRow(kind: item.kind, state: .connected(PIMServicePresentation(source: source))) {}
        } else if let connection = item.connection {
            AccountServiceSetupRow(
                kind: item.kind, state: .connect(isBusy: connecting.isRunning(item.kind, in: model))
            ) {
                connecting.start(PIMServiceRequest(account: account, kind: item.kind, connection: connection))
            }
            .disabled(model.isBusyConnecting)
        }
    }
}

public extension PIMSourceSettingsModel {
    /// Whether the account has any calendar, contacts or tasks connected.
    func hasServices(for account: BrevAccount) -> Bool {
        sources.contains { $0.linkedAccountID == account.id }
    }

    /// Whether a service is being connected right now.
    var isBusyConnecting: Bool { isConnecting || pendingGoogleAccountID != nil }
}

/// Symbol and name leading, state trailing. On iPhone and iPad the whole row answers a tap.
private struct AccountServiceSetupRow: View {
    enum State {
        case connected(PIMServicePresentation)
        case failed(PIMServicePresentation, isBusy: Bool)
        case connect(isBusy: Bool)
    }

    @Environment(\.brevTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize

    let kind: PIMSourceKind
    let state: State
    /// Connects the service, or tries again. A connected one has nothing to press.
    let perform: () -> Void

    var body: some View {
        #if os(iOS)
        if case .connected = state {
            label
        } else {
            Button(action: perform) { label }
                .buttonStyle(.plain)
        }
        #else
        label
        #endif
    }

    private var label: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.xxs))
            : AnyLayout(HStackLayout(spacing: BrevSpacing.sm))
        return layout {
            HStack(spacing: SettingsLayout.symbolSpacing) {
                SettingsSymbol(symbolName: kind.serviceSymbolName)
                Text(verbatim: kind.serviceTitle)
                    .brevFont(.body, desktopSize: 14)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: BrevSpacing.sm) }
            trailing
        }
        #if os(macOS)
        // As tall with a state as with a button.
        .frame(minHeight: 24)
        #endif
        .padding(.vertical, BrevSpacing.md)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var trailing: some View {
        switch state {
        case .connected(let service):
            HStack(spacing: BrevSpacing.xs) {
                if !service.needsAttention {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(theme.success.color)
                        .accessibilityHidden(true)
                }
                Text(verbatim: service.state)
                    .foregroundStyle((service.needsAttention ? theme.warning : theme.textSecondary).color)
            }
            .brevFont(.body, desktopSize: 13)
        case .failed(let service, let isBusy):
            HStack(spacing: BrevSpacing.sm) {
                Text(verbatim: service.state)
                    .brevFont(.body, desktopSize: 13)
                    .foregroundStyle(theme.warning.color)
                action(String(localized: "Try Again", bundle: .module), isBusy: isBusy)
            }
        case .connect(let isBusy):
            action(String(localized: "Connect", bundle: .module), isBusy: isBusy)
        }
    }

    private func action(_ title: String, isBusy: Bool) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            if isBusy { ProgressView().controlSize(.small) }
            #if os(macOS)
            BrevButton(verbatim: title, style: .secondary, size: .compact, action: perform)
            #else
            Text(verbatim: title)
                .brevFont(.body)
                .fontWeight(.medium)
                .foregroundStyle((isEnabled ? theme.semanticAccent : theme.textSecondary).color)
            #endif
        }
    }
}
