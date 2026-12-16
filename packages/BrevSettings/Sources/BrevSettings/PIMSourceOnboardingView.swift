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

enum PIMSourceSetupCopy {
    static let syncConsent = String(
        localized: "Brev saves a copy on this device and syncs now and in the background.",
        bundle: .module
    )

    static let editingConsent = String(
        localized: "Editing lets you create, change and delete items where the server allows it.",
        bundle: .module
    )
    static let googleGuidance = String(
        localized: "Choose editing or read-only access for each service before signing in with Google.",
        bundle: .module
    )

    static let davTitle = String(localized: "addDavSource.action", bundle: .module)
    static let connectAndSync = String(localized: "Connect and sync", bundle: .module)
}

/// Make the access level explicit before starting a single Google authorization.
struct PIMGoogleConnectionButton<Content: View>: View {
    let kind: PIMSourceKind
    let connect: (Bool) -> Void
    @ViewBuilder let button: (@escaping () -> Void) -> Content
    @State private var choosingAccess = false

    var body: some View {
        button { choosingAccess = true }
            .alert(title, isPresented: $choosingAccess) {
                Button(String(localized: "Connect with editing", bundle: .module)) { connect(true) }
                    .keyboardShortcut(.defaultAction)
                Button(String(localized: "Connect read-only", bundle: .module)) { connect(false) }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: {
                Text(verbatim: PIMSourceSetupCopy.editingConsent)
            }
    }

    private var title: String {
        switch kind {
        case .calendar: String(localized: "Connect Google Calendar?", bundle: .module)
        case .contacts: String(localized: "Connect Google Contacts?", bundle: .module)
        case .tasks: String(localized: "Connect Google Tasks?", bundle: .module)
        }
    }
}

/// Optional connections following successful new mail account setup.
public struct PIMSourceOnboardingView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let account: BrevAccount
    private let model: PIMSourceSettingsModel
    private let kinds: [PIMSourceKind]
    private let onFinish: () -> Void

    @State private var davKind: PIMSourceKind?
    @State private var pendingKind: PIMSourceKind?
    @State private var allowEditing = true

    /// Offers only services wired for the new account. No authorization runs until a row is chosen.
    public init(
        account: BrevAccount,
        model: PIMSourceSettingsModel,
        kinds: [PIMSourceKind],
        onFinish: @escaping () -> Void
    ) {
        self.account = account
        self.model = model
        self.kinds = kinds
        self.onFinish = onFinish
    }

    private var linkedSources: [PIMSource] {
        model.sources.filter { $0.linkedAccountID == account.id }
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                        HStack(spacing: BrevSpacing.sm) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(theme.success.color)
                                .accessibilityHidden(true)
                            Text("Mail is connected", bundle: .module)
                                .brevFont(.headline)
                        }
                        Text(verbatim: account.emailAddress)
                            .brevFont(.subheadline)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .accessibilityElement(children: .combine)
                }
                Section {
                    ForEach(kinds, id: \.self) { kind in
                        serviceRow(kind)
                    }
                } header: {
                    Text(verbatim: PIMSourceSetupCopy.syncConsent)
                        .textCase(nil)
                        .fixedSize(horizontal: false, vertical: true)
                } footer: {
                    Text(verbatim: setupGuidance)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = model.lastError {
                    SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: error, tone: .warning)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(Text("Choose what to sync", bundle: .module))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(action: onFinish) {
                            Text(linkedSources.isEmpty ? "Mail only" : "Done", bundle: .module)
                        }
                        .disabled(pendingKind != nil || model.isConnecting)
                    }
                }
                .navigationDestination(item: $davKind) { kind in
                    davSetup(kind)
                }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 500, minHeight: 490)
        #endif
        .interactiveDismissDisabled(pendingKind != nil || model.isConnecting)
        .task { if model.sources.isEmpty { await model.load() } }
        .task(id: pendingKind) {
            guard let pendingKind else { return }
            defer { self.pendingKind = nil }
            if let source = linkedSources.first(where: { $0.kind == pendingKind }) {
                await model.initialSync(sourceID: source.id)
            } else {
                await model.enableGoogleFeature(accountID: account.id, kind: pendingKind, allowEditing: allowEditing)
            }
        }
    }

    private var setupGuidance: String {
        if model.canEnableGoogleFeatures {
            return PIMSourceSetupCopy.googleGuidance
        }
        return String(
            localized: "If your provider supports CalDAV or CardDAV, sign in separately for each service.",
            bundle: .module
        )
    }

    private func serviceRow(_ kind: PIMSourceKind) -> some View {
        let source = linkedSources.first { $0.kind == kind }
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading))
            : AnyLayout(HStackLayout())
        return layout {
            Label {
                Text(verbatim: title(kind))
                    .foregroundStyle(theme.textPrimary.color)
            } icon: {
                Image(systemName: symbol(kind))
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(theme.semanticAccent.color)
                    .frame(width: 32, height: 32)
                    .background(theme.semanticAccent.color.opacity(0.12), in: RoundedRectangle(cornerRadius: BrevRadius.md))
            }
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: BrevSpacing.sm) }
            if pendingKind == kind {
                ProgressView()
                    .controlSize(.small)
            } else if let source {
                if source.status == .failed, source.syncEnabled {
                    Button(String(localized: "Retry", bundle: .module)) { pendingKind = kind }
                } else {
                    Text(verbatim: status(source))
                        .foregroundStyle(theme.textSecondary.color)
                }
            } else if model.canEnableGoogleFeatures {
                PIMGoogleConnectionButton(kind: kind, connect: { editing in
                    allowEditing = editing
                    pendingKind = kind
                }) { action in
                    Button(String(localized: "Connect", bundle: .module), action: action)
                }
            } else {
                Button(String(localized: "Connect", bundle: .module)) { davKind = kind }
            }
        }
        #if os(iOS)
        .frame(minHeight: 44)
        #endif
        .disabled(pendingKind != nil || model.isLoading || model.isConnecting)
        .accessibilityElement(children: .combine)
    }

    private func davSetup(_ kind: PIMSourceKind) -> some View {
        var form = PIMDAVConnectForm()
        form.address = account.emailAddress
        form.username = account.emailAddress
        form.kind = switch kind {
        case .calendar: .calendar
        case .contacts: .contacts
        case .tasks: .tasks
        }
        return PIMSourceConnectSheet(
            title: title(kind),
            submitTitle: PIMSourceSetupCopy.connectAndSync,
            showsEndpointFields: true,
            isSubmitting: model.isConnecting,
            connectError: model.lastError,
            isPushed: true,
            initialForm: form
        ) { form in
            await model.connectDAV(form, linkedAccountID: account.id)
        }
    }

    private func status(_ source: PIMSource) -> String {
        if source.status == .ready, !source.syncEnabled {
            return String(localized: "Sync paused", bundle: .module)
        }
        return PIMSourceStatusPresenter.presentation(for: source.status).title
    }

    private func title(_ kind: PIMSourceKind) -> String {
        switch kind {
        case .calendar: String(localized: "Calendar", bundle: .module)
        case .contacts: String(localized: "Contacts", bundle: .module)
        case .tasks: String(localized: "Tasks", bundle: .module)
        }
    }

    private func symbol(_ kind: PIMSourceKind) -> String {
        switch kind {
        case .calendar: "calendar"
        case .contacts: "person.crop.circle"
        case .tasks: "checklist"
        }
    }
}
