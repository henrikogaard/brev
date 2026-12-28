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

// MARK: - Setup

/// The services of an account that was just added, for the last step of account
/// setup. Nothing connects until a row is chosen.
public struct AccountServicesList: View {
    @Environment(\.brevTheme) private var theme

    private let account: BrevAccount
    private let model: PIMSourceSettingsModel

    /// Creates the list from the account and its session's services.
    public init(account: BrevAccount, model: PIMSourceSettingsModel) {
        self.account = account
        self.model = model
    }

    public var body: some View {
        let services = model.services(for: account)
        let shape = RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous)
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            if let error = model.lastError {
                BrevInlineStatus(message: error, tone: .warning, onDismiss: { model.dismissError() }, lineLimit: nil)
            }
            VStack(spacing: 0) {
                ForEach(services) { item in
                    if item.id != services.first?.id { BrevDivider() }
                    AccountServiceRow(account: account, item: item, model: model)
                        .padding(.vertical, BrevSpacing.md)
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, BrevSpacing.md)
            .background(shape.fill(theme.bgSecondary.color))
            .overlay { shape.strokeBorder(theme.border.color, lineWidth: 1) }
            Text(verbatim: PIMSourceSetupCopy.syncConsent)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .environment(\.pimServiceRowsDrawChevron, true)
        .task { if model.sources.isEmpty { await model.load() } }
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

private struct PIMServiceRowsDrawChevronKey: EnvironmentKey {
    #if os(macOS)
    static let defaultValue = true
    #else
    static let defaultValue = false
    #endif
}

private extension EnvironmentValues {
    /// Whether rows draw the arrow that says they open something. A `Form` on
    /// iPhone and iPad draws its own.
    var pimServiceRowsDrawChevron: Bool {
        get { self[PIMServiceRowsDrawChevronKey.self] }
        set { self[PIMServiceRowsDrawChevronKey.self] = newValue }
    }
}

// MARK: - Rows

/// One service of an account: its state, or the button that connects it. The
/// row opens the service's own page, a dialog on the Mac.
struct AccountServiceRow: View {
    let account: BrevAccount
    let item: AccountServiceItem
    let model: PIMSourceSettingsModel

    var body: some View {
        if item.connection == .google {
            // One authorization at a time; the row stays readable meanwhile.
            PIMGoogleConnectionButton(kind: item.kind, connect: connectGoogle) { start in
                Button(action: start) {
                    PIMServiceRowLabel(
                        title: item.kind.serviceTitle,
                        symbolName: item.kind.serviceSymbolName,
                        state: .connect(isBusy: model.pendingGoogleAccountID == account.id)
                    )
                }
                .buttonStyle(.plain)
            }
            .disabled(model.pendingGoogleAccountID != nil || model.isLoading)
        } else {
            PIMServiceLink(
                title: item.kind.serviceTitle,
                symbolName: item.kind.serviceSymbolName,
                source: item.source,
                model: model
            ) {
                PIMServerConnectForm(account: account, kind: item.kind, model: model)
            }
        }
    }

    private func connectGoogle(allowEditing: Bool) {
        Task {
            await model.enableGoogleFeature(accountID: account.id, kind: item.kind, allowEditing: allowEditing)
        }
    }
}

/// A connected server that belongs to no mail account.
struct OtherSourceRow: View {
    let source: PIMSource
    let model: PIMSourceSettingsModel

    var body: some View {
        PIMServiceLink(
            title: source.displayName,
            detail: source.kind.serviceTitle,
            symbolName: source.kind.serviceSymbolName,
            source: source,
            model: model
        ) {
            EmptyView()
        }
    }
}

/// “Connect a server…”, for calendars, contacts and tasks without a mail account.
struct ConnectServerButton: View {
    let model: PIMSourceSettingsModel
    #if os(macOS)
    @State private var isOpen = false
    #else
    @Environment(\.brevTheme) private var theme
    #endif

    static var title: String { String(localized: "connectServer.action", bundle: .module) }

    var body: some View {
        #if os(macOS)
        SettingsButton(Self.title, systemImage: SettingsButton.addSymbol) { isOpen = true }
            .sheet(isPresented: $isOpen) {
                NewServerPage(model: model)
            }
        #else
        NavigationLink {
            NewServerPage(model: model)
        } label: {
            Label(Self.title, systemImage: "plus.circle.fill")
                .foregroundStyle(theme.semanticAccent.color)
        }
        #endif
    }
}

/// Connects a server and then shows it, so its calendars can be chosen at once.
private struct NewServerPage: View {
    let model: PIMSourceSettingsModel
    @State private var connectedID: PIMSource.ID?

    var body: some View {
        PIMServicePage(source: model.sources.first { $0.id == connectedID }, model: model) {
            PIMServerConnectForm(account: nil, kind: nil, model: model) { connectedID = $0 }
        }
    }
}

/// A row that opens a service's page: pushed on iPhone and iPad, a dialog on
/// the Mac.
private struct PIMServiceLink<Unconnected: View>: View {
    let title: String
    var detail: String?
    let symbolName: String
    let source: PIMSource?
    let model: PIMSourceSettingsModel
    @ViewBuilder let unconnected: () -> Unconnected
    #if os(macOS)
    @State private var isOpen = false
    #endif

    var body: some View {
        #if os(macOS)
        Button { isOpen = true } label: { label }
            .buttonStyle(.plain)
            .sheet(isPresented: $isOpen) { page }
        #else
        NavigationLink { page } label: { label }
        #endif
    }

    private var page: some View {
        PIMServicePage(source: source, model: model, unconnected: unconnected)
    }

    private var label: some View {
        PIMServiceRowLabel(
            title: title,
            detail: detail,
            symbolName: symbolName,
            state: source.map { source in
                .connected(PIMServicePresentation(source: source), isBusy: model.pendingSourceID == source.id)
            } ?? .connect(isBusy: false)
        )
    }
}

/// Symbol and name leading, state trailing.
private struct PIMServiceRowLabel: View {
    enum State {
        case connected(PIMServicePresentation, isBusy: Bool)
        case connect(isBusy: Bool)
    }

    @Environment(\.brevTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.pimServiceRowsDrawChevron) private var drawsChevron

    let title: String
    var detail: String?
    let symbolName: String
    let state: State

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.xxs))
            : AnyLayout(HStackLayout(spacing: BrevSpacing.sm))
        layout {
            HStack(spacing: SettingsLayout.symbolSpacing) {
                SettingsSymbol(symbolName: symbolName)
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text(verbatim: title)
                        .brevFont(.body, desktopSize: 14)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(verbatim: detail)
                            .settingsListDetail()
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: BrevSpacing.sm) }
            trailing
        }
        #if os(macOS)
        .frame(minHeight: 24)
        #endif
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var trailing: some View {
        HStack(spacing: BrevSpacing.sm) {
            if isBusy {
                ProgressView()
                    .controlSize(.small)
            }
            switch state {
            case .connected(let service, _):
                Text(verbatim: service.state)
                    .brevFont(.body, desktopSize: 13)
                    .foregroundStyle((service.needsAttention ? theme.warning : theme.textSecondary).color)
                if drawsChevron {
                    Image(systemName: "chevron.right")
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHidden(true)
                }
            case .connect:
                Text("Connect", bundle: .module)
                    .brevFont(.body, desktopSize: 13)
                    .fontWeight(.medium)
                    .foregroundStyle((isEnabled ? theme.semanticAccent : theme.textSecondary).color)
            }
        }
    }

    private var isBusy: Bool {
        switch state {
        case .connected(_, let isBusy), .connect(let isBusy): isBusy
        }
    }
}

// MARK: - Page

/// What a service's row opens: the service once it is connected, and until then
/// the form that connects it. The page closes when the service is removed.
struct PIMServicePage<Unconnected: View>: View {
    @Environment(\.dismiss) private var dismiss

    let source: PIMSource?
    let model: PIMSourceSettingsModel
    @ViewBuilder let unconnected: () -> Unconnected

    /// The service as it last was, shown while the page closes after a removal.
    @State private var lastSource: PIMSource?

    var body: some View {
        Group {
            // A new source is stored before its first sync has finished. The
            // form keeps the page until then: it owns the running connection.
            if let shown = source ?? lastSource, !model.isConnecting {
                PIMServiceDetailView(source: shown, model: model)
            } else {
                unconnected()
            }
        }
        .onChange(of: source, initial: true) { _, source in
            if let source {
                lastSource = source
            } else if lastSource != nil {
                dismiss()
            }
        }
    }
}
