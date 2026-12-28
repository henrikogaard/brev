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

/// The shared contact card presented from the sender panel (#10).
///
/// Resolves the contact's source, collection, and group names from the
/// cache so the card shows the same provenance the Contacts surface
/// renders. Edit and Delete go through ContactsEditingModel, gated on
/// canEdit, so a read-only or removed source shows a read-only card.
struct SenderContactDetailSheet: View {
    @Environment(\.brevTheme) private var theme

    let contact: PIMContact
    let actions: MailSenderContactActions
    let onClose: () -> Void
    /// Called after a mutation (edit or delete) so the caller reloads.
    let onChanged: () -> Void
    /// Opens the contact in the full Contacts surface via its
    /// brev://contact deep link (#10); nil hides the action.
    let onOpenInContacts: (() -> Void)?

    @State private var source: PIMSource?
    @State private var collection: PIMCollection?
    @State private var groupNames: [String] = []
    @State private var isEditing = false
    @State private var errorMessage: String?

    var body: some View {
        card
            .task { await loadProvenance() }
            .sheet(isPresented: $isEditing) {
                if let editing = actions.editing {
                    ContactEditorView(
                        editing: editing,
                        contact: contact,
                        source: source,
                        onSaved: { onChanged() }
                    )
                }
            }
    }

    #if os(iOS)
    private var card: some View {
        NavigationStack {
            page
                .safeAreaInset(edge: .bottom) { failure }
                .navigationTitle(String(localized: "Contact", bundle: .module))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Done", bundle: .module), action: onClose)
                    }
                }
        }
    }
    #else
    private var card: some View {
        VStack(spacing: 0) {
            page
            BrevDivider()
            HStack(spacing: BrevSpacing.md) {
                failure
                Spacer(minLength: 0)
                BrevButton("Done", style: .secondary, bundle: .module, action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(BrevSpacing.lg)
        }
        .frame(width: 480, height: 520)
    }
    #endif

    private var page: some View {
        PIMDetailEditor(
            source: source,
            collection: collection,
            canAuthor: actions.editing?.canAuthor == true,
            canEdit: actions.canEdit(contact),
            openEditor: {
                await actions.editing?.load()
                guard !Task.isCancelled, actions.canEdit(contact) else { return }
                await loadProvenance()
                if !Task.isCancelled { isEditing = true }
            }
        ) { onEdit in
            ContactDetailView(
                contact: contact,
                collection: collection,
                source: source,
                groupNames: groupNames,
                onEdit: onEdit,
                onDelete: actions.canEdit(contact) ? { Task { await delete() } } : nil,
                onOpenInContacts: onOpenInContacts
            )
        }
    }

    @ViewBuilder
    private var failure: some View {
        if let errorMessage {
            BrevInlineStatus(message: errorMessage, tone: .danger, lineLimit: nil)
                .brevInlineStatusPlacement(.form)
            #if os(iOS)
                .padding(BrevSpacing.md)
            #endif
        }
    }

    private func loadProvenance() async {
        source = await actions.source(for: contact)
        collection = await actions.collection(for: contact)
        groupNames = await actions.groupNames(for: contact)
    }

    private func delete() async {
        guard let editing = actions.editing else { return }
        do {
            try await editing.delete(contact)
            onChanged()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }
}
