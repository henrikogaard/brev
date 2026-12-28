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

extension PIMSourceKind {
    /// The name of the kind, as on the switches and in source lists.
    var settingsTitle: String {
        switch self {
        case .calendar: String(localized: "Calendar", bundle: .module)
        case .contacts: String(localized: "Contacts", bundle: .module)
        case .tasks: String(localized: "Tasks", bundle: .module)
        }
    }
}

// MARK: - Google access

/// Makes the access level explicit before a Google sign-in starts.
struct PIMGoogleAccessQuestion: ViewModifier {
    /// The service someone wants to connect. Setting it asks the question.
    @Binding var kind: PIMSourceKind?
    /// Receives the service and whether Brev may change what is in it.
    let connect: (PIMSourceKind, Bool) -> Void

    func body(content: Content) -> some View {
        content.alert(
            title,
            isPresented: Binding(get: { kind != nil }, set: { if !$0 { kind = nil } }),
            presenting: kind
        ) { kind in
            Button(String(localized: "Connect with editing", bundle: .module)) { connect(kind, true) }
                .keyboardShortcut(.defaultAction)
            Button(String(localized: "Connect read-only", bundle: .module)) { connect(kind, false) }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: { _ in
            Text(verbatim: PIMSourceSetupCopy.editingConsent)
        }
    }

    private var title: String {
        switch kind {
        case .calendar, nil: String(localized: "Connect Google Calendar?", bundle: .module)
        case .contacts: String(localized: "Connect Google Contacts?", bundle: .module)
        case .tasks: String(localized: "Connect Google Tasks?", bundle: .module)
        }
    }
}

/// A button that asks for the access level before a single Google authorization.
struct PIMGoogleConnectionButton<Content: View>: View {
    let kind: PIMSourceKind
    let connect: (Bool) -> Void
    @ViewBuilder let button: (@escaping () -> Void) -> Content
    @State private var requestedKind: PIMSourceKind?

    var body: some View {
        button { requestedKind = kind }
            .modifier(PIMGoogleAccessQuestion(kind: $requestedKind) { _, editing in connect(editing) })
    }
}

// MARK: - DAV forms

/// A CalDAV or CardDAV source someone is about to connect.
struct PIMSourceConnection: Hashable, Identifiable {
    /// The mail account it belongs to. Nil for a source of its own.
    var account: BrevAccount?
    /// What it holds. Nil lets the form ask.
    var kind: PIMSourceKind?

    var id: Self { self }

    /// The form, filled in with what the account already says.
    var form: PIMDAVConnectForm? {
        guard let account, let kind else { return nil }
        var form = PIMDAVConnectForm()
        form.address = account.emailAddress
        form.username = account.emailAddress
        form.kind = switch kind {
        case .calendar: .calendar
        case .contacts: .contacts
        case .tasks: .tasks
        }
        return form
    }
}

/// Shows the forms that connect a DAV source or ask for a new password for one.
///
/// Attach it to a page, outside its `Form`: a navigation stack does not find a
/// destination inside a lazy container, and a sheet on a group closes Settings
/// (see `SettingsGroup`).
struct PIMSourceForms: ViewModifier {
    let model: PIMSourceSettingsModel
    @Binding var connection: PIMSourceConnection?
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

    func body(content: Content) -> some View {
        content
            .navigationDestination(item: connectionBinding(pushed: true)) { connectForm($0, isPushed: true) }
            .navigationDestination(item: reconnectionBinding(pushed: true)) { reconnectForm($0, isPushed: true) }
            .sheet(item: connectionBinding(pushed: false)) { connectForm($0, isPushed: false) }
            .sheet(item: reconnectionBinding(pushed: false)) { reconnectForm($0, isPushed: false) }
    }

    private func connectionBinding(pushed: Bool) -> Binding<PIMSourceConnection?> {
        Binding(get: { pushesForms == pushed ? connection : nil }, set: { connection = $0 })
    }

    private func reconnectionBinding(pushed: Bool) -> Binding<PIMSource?> {
        Binding(
            get: { pushesForms == pushed ? model.credentialSheetSource : nil },
            set: { model.credentialSheetSource = $0 }
        )
    }

    private func connectForm(_ connection: PIMSourceConnection, isPushed: Bool) -> some View {
        PIMSourceConnectSheet(
            title: connection.kind?.settingsTitle ?? PIMSourceSetupCopy.davTitle,
            submitTitle: PIMSourceSetupCopy.connectAndSync,
            showsEndpointFields: true,
            isSubmitting: model.isConnecting,
            connectError: model.lastError,
            isPushed: isPushed,
            initialForm: connection.form
        ) { form in
            await model.connectDAV(form, linkedAccountID: connection.account?.id)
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
}

extension View {
    /// Loads the calendar, contact and task sources a page shows and keeps them current.
    func loadsPIMSources(_ model: PIMSourceSettingsModel?) -> some View {
        task { await model?.load() }
            .task { await model?.observeSourceChanges() }
    }
}
