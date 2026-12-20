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
import SwiftUI

/// The only provider action available from the Edit prompt is requesting
/// permission for the selected source. Saving remains the editor's job.
@MainActor
struct PIMEditingAccess {
    let coordinator: PIMSourceCoordinator
    let authorizeGoogle: AppSession.GooglePIMEnablementCoordinator?

    func canRequest(_ source: PIMSource, in collection: PIMCollection?) -> Bool {
        source.canRequestEditing(in: collection) && (source.provider != .google || authorizeGoogle != nil)
    }

    @discardableResult
    func enable(_ source: PIMSource) async throws -> PIMSource {
        guard let current = try await coordinator.source(id: source.id),
              current.canToggleEditing, current.kind == source.kind,
              current.provider == source.provider, current.linkedAccountID == source.linkedAccountID
        else { throw unavailable }
        if current.enabledCapabilities.contains(.write) { return current }
        if current.provider == .google {
            guard let accountID = current.linkedAccountID, let authorizeGoogle else { throw unavailable }
            try await authorizeGoogle(accountID, current.kind, true)
        }
        try Task.checkCancellation()
        // A different window can disconnect this source during authorization.
        guard try await coordinator.source(id: source.id)?.canToggleEditing == true else { throw unavailable }
        return try await coordinator.setWriteEnabled(true, for: source.id)
    }

    private var unavailable: MailBackendError {
        .backendSpecific(message: String(localized: "Editing is unavailable for this source.", bundle: .module))
    }
}

extension EnvironmentValues {
    @Entry var pimEditingAccess: PIMEditingAccess?
}

/// A read-only preference can only change after confirmation. Existing grants
/// take the direct path. Delete and task completion still require a writable target.
struct PIMDetailEditor<Content: View>: View {
    @Environment(\.pimEditingAccess) private var access
    let source: PIMSource?
    let collection: PIMCollection?
    let canAuthor: Bool
    let canEdit: Bool
    let openEditor: () async -> Void
    @ViewBuilder let content: ((() -> Void)?) -> Content

    @State private var confirming = false
    @State private var requestedSource: PIMSource?
    @State private var failure: String?

    var body: some View {
        content(editAction)
            .alert(title, isPresented: $confirming, presenting: source) { source in
                Button(String(localized: "Allow editing", bundle: .module)) { requestedSource = source }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: { source in
                Text(String(
                    localized: "You’ll be able to create, change and delete items in “\(source.displayName)”. You can turn editing off in Settings.",
                    bundle: .module
                ))
            }
            .alert(String(localized: "Couldn’t allow editing", bundle: .module), isPresented: Binding(
                get: { failure != nil },
                set: { if !$0 { failure = nil } }
            )) {
                Button(String(localized: "OK", bundle: .module), role: .cancel) {}
            } message: {
                Text(verbatim: failure ?? "")
            }
            .task(id: requestedSource?.id) {
                guard let requestedSource, let access else { return }
                defer { self.requestedSource = nil }
                do {
                    try await access.enable(requestedSource)
                    try Task.checkCancellation()
                    await openEditor()
                } catch is CancellationError {
                    return
                } catch GoogleOAuthFlowError.userCancelled {
                    return
                } catch {
                    failure = error.localizedDescription
                }
            }
    }

    private var editAction: (() -> Void)? {
        if canEdit { return { Task { await openEditor() } } }
        guard canAuthor, let source, access?.canRequest(source, in: collection) == true else { return nil }
        return { if requestedSource == nil { confirming = true } }
    }

    private var title: String {
        switch source?.kind {
        case .calendar: String(localized: "Allow event editing?", bundle: .module)
        case .contacts: String(localized: "Allow contact editing?", bundle: .module)
        case .tasks: String(localized: "Allow task editing?", bundle: .module)
        case nil: ""
        }
    }
}
