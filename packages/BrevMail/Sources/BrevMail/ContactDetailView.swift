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
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Read-only detail pane for one cached contact (ADR-0072).
///
/// Shows every field the shared model carries: monogram or photo, name,
/// nickname, job title and organization, labeled emails/phones/URLs/
/// addresses/dates, note, and group memberships. Source and collection
/// provenance close the pane so ownership stays visible. Photos render
/// only when Brev holds the bytes — remote photoURLs stay unfetched
/// (ADR-0006) and fall back to the monogram. When the parent supplies
/// edit or delete actions (writable source, issue #9) an action row
/// appears under the header; the delete confirmation names the provider
/// impact so remote deletion is never mistaken for a local cache clear.
/// Duplicate suggestions, when supplied, are review-only — each row
/// navigates to the candidate and nothing ever merges automatically.
public struct ContactDetailView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL

    let contact: PIMContact
    let collection: PIMCollection?
    let source: PIMSource?
    /// Group display names the contact belongs to (resolved by the
    /// caller from the source's collections).
    let groupNames: [String]
    /// Opens the editor for this contact; nil hides the Edit action.
    let onEdit: (() -> Void)?
    /// Deletes the contact remotely and from the cache; nil hides the
    /// Delete action.
    let onDelete: (() -> Void)?
    /// Review-first duplicate suggestions; empty hides the section.
    let duplicates: [ContactDuplicateSuggestions.Candidate]
    /// Opens a suggested candidate for review; nil keeps rows read-only.
    let onReviewDuplicate: ((PIMContact) -> Void)?
    /// Whether this contact has a queued offline edit waiting to sync.
    let isPendingSync: Bool

    @State private var showsDeleteConfirmation = false

    public init(
        contact: PIMContact,
        collection: PIMCollection? = nil,
        source: PIMSource? = nil,
        groupNames: [String] = [],
        onEdit: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        duplicates: [ContactDuplicateSuggestions.Candidate] = [],
        onReviewDuplicate: ((PIMContact) -> Void)? = nil,
        isPendingSync: Bool = false
    ) {
        self.contact = contact
        self.collection = collection
        self.source = source
        self.groupNames = groupNames
        self.onEdit = onEdit
        self.onDelete = onDelete
        self.duplicates = duplicates
        self.onReviewDuplicate = onReviewDuplicate
        self.isPendingSync = isPendingSync
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                header.pimDetailMenu(link: deepLinkURL, hint: linkHint)
                if showsActionRow {
                    actionRow
                }
                if let hint = PIMDetailEditabilityHint.text(
                    source: source,
                    collection: collection,
                    editActionsAvailable: onEdit != nil || onDelete != nil
                ) {
                    BrevInlineStatus(
                        message: hint,
                        tone: .info,
                        lineLimit: nil
                    )
                }
                #if os(macOS)
                if !emails.isEmpty, !phones.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: BrevSpacing.xl) {
                            contactMethods
                        }
                        .frame(minWidth: 600, alignment: .leading)
                        VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                            contactMethods
                        }
                    }
                } else {
                    contactMethods
                }
                #else
                contactMethods
                #endif
                if !urls.isEmpty {
                    urlsSection
                }
                if !contact.dates.isEmpty {
                    datesSection
                }
                if !contact.addresses.isEmpty {
                    addressesSection
                }
                if let note = contact.note, !note.isEmpty {
                    detailSection(
                        title: String(localized: "Notes", bundle: .module),
                        symbol: "text.alignleft"
                    ) {
                        Text(note)
                            .brevFont(.body)
                            .foregroundStyle(theme.textPrimary.color)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if !groupNames.isEmpty {
                    detailSection(
                        title: String(localized: "Groups", bundle: .module),
                        symbol: "person.3"
                    ) {
                        Text(groupNames.joined(separator: ", "))
                            .brevFont(.body)
                            .foregroundStyle(theme.textPrimary.color)
                    }
                }
                if !duplicates.isEmpty {
                    duplicatesSection
                }
                provenanceFooter
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .padding(BrevSpacing.xl)
        }
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            String(localized: "Contact details", bundle: .module)
        )
        .confirmationDialog(
            String(localized: "Delete this contact?", bundle: .module),
            isPresented: $showsDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button(
                String(localized: "Delete Contact", bundle: .module),
                role: .destructive
            ) {
                onDelete?()
            }
            Button(
                String(localized: "Cancel", bundle: .module),
                role: .cancel
            ) {}
        } message: {
            Text(String(
                localized:
                "This permanently deletes the contact from \(source?.displayName ?? String(localized: "the provider", bundle: .module)) and removes it from the local cache.",
                bundle: .module
            ))
        }
    }

    // MARK: - Actions

    private var actionRow: some View {
        PIMDetailActions(
            onEdit: onEdit,
            onDelete: onDelete == nil ? nil : { showsDeleteConfirmation = true },
            link: deepLinkURL,
            linkHint: linkHint
        )
    }

    private var linkHint: String {
        String(localized: "Copies a link that reopens this contact in Brev", bundle: .module)
    }

    /// The Mac has Copy Link in a menu beside the title, so the row needs a button of its own.
    private var showsActionRow: Bool {
        #if os(macOS)
        onEdit != nil || onDelete != nil
        #else
        onEdit != nil || onDelete != nil || deepLinkURL != nil
        #endif
    }

    /// The brev:// link that reopens this cached contact (#10).
    private var deepLinkURL: URL? {
        PIMDeepLinkPolicy.url(forContactID: contact.id)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: BrevSpacing.md) {
            if let data = contact.photoData,
               let image = photoImage(data) {
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: 56, height: 56)
                    .clipShape(Circle())
                    .accessibilityHidden(true)
            } else {
                ContactMonogram(contact: contact, diameter: 56)
            }

            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(contact.displayName)
                    .brevFont(.title)
                    .foregroundStyle(theme.textPrimary.color)
                if let nickname = contact.nickname, !nickname.isEmpty {
                    Text(String(
                        localized: "\u{201C}\(nickname)\u{201D}",
                        bundle: .module
                    ))
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                }
                #if os(iOS)
                let subtitle = ContactPresentation.subtitle(for: contact, includesContactMethods: false)
                #else
                let subtitle = ContactPresentation.subtitle(for: contact)
                #endif
                if let subtitle {
                    Text(subtitle)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                }
                if isPendingSync {
                    PIMPendingSyncBadge()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Field sections

    private func fieldLabel(_ label: String?, fallback: String) -> some View {
        Text(ContactPresentation.fieldLabel(label, fallback: fallback))
            .brevFont(.caption)
            .foregroundStyle(theme.textTertiary.color)
    }

    private var emails: [PIMContactField] { contact.emails.filter { !$0.value.allSatisfy(\.isWhitespace) } }
    private var phones: [PIMContactField] { contact.phones.filter { !$0.value.allSatisfy(\.isWhitespace) } }
    private var urls: [PIMContactField] { contact.urls.filter { !$0.value.allSatisfy(\.isWhitespace) } }

    private func contactMethod<Content: View>(
        _ field: PIMContactField, fallback: String, @ViewBuilder content: () -> Content
    ) -> some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            HStack(spacing: BrevSpacing.xs) {
                content()
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                copyButton(field.value)
            }
            if let label = field.label, !label.isEmpty {
                fieldLabel(label, fallback: fallback)
            }
        }
        #else
        HStack {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                content()
                fieldLabel(field.label, fallback: fallback)
            }
            Spacer(minLength: BrevSpacing.sm)
            copyButton(field.value)
        }
        #endif
    }

    private func copyButton(_ value: String) -> some View {
        Button {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            #else
            UIPasteboard.general.string = value
            #endif
        } label: {
            Image(systemName: "doc.on.doc")
                .foregroundStyle(theme.semanticAccent.color)
            #if os(iOS)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            #endif
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Copy", bundle: .module))
        .accessibilityValue(value)
        .help(String(localized: "Copy", bundle: .module))
    }

    @ViewBuilder
    private var contactMethods: some View {
        if !emails.isEmpty {
            detailSection(
                title: String(localized: "Email", bundle: .module),
                symbol: "envelope"
            ) {
                ForEach(
                    Array(emails.enumerated()),
                    id: \.offset
                ) { _, field in
                    contactMethod(field, fallback: String(localized: "Email", bundle: .module)) {
                        if let url = URL(
                            string: "mailto:\(field.value)"
                        ) {
                            Button {
                                openURL(url)
                            } label: {
                                Text(field.value)
                                    .brevFont(.body)
                                    .foregroundStyle(theme.semanticAccent.color)
                                #if os(iOS)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                #endif
                            }
                            .buttonStyle(.plain)
                        } else {
                            fieldText(field.value)
                        }
                    }
                }
            }
        }
        if !phones.isEmpty {
            detailSection(
                title: String(localized: "Phone", bundle: .module),
                symbol: "phone"
            ) {
                ForEach(
                    Array(phones.enumerated()),
                    id: \.offset
                ) { _, field in
                    contactMethod(field, fallback: String(localized: "Phone", bundle: .module)) {
                        fieldText(field.value)
                    }
                }
            }
        }
    }

    private var addressesSection: some View {
        detailSection(
            title: String(localized: "Addresses", bundle: .module),
            symbol: "mappin"
        ) {
            ForEach(
                Array(contact.addresses.enumerated()),
                id: \.offset
            ) { _, address in
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text(ContactPresentation.addressText(for: address))
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                    fieldLabel(
                        address.label,
                        fallback: String(
                            localized: "Address",
                            bundle: .module
                        )
                    )
                }
            }
        }
    }

    private func fieldText(_ value: String) -> some View {
        Text(value)
            .brevFont(.body)
            .foregroundStyle(theme.textPrimary.color)
            .textSelection(.enabled)
    }

    /// Labeled URLs — tapping opens the link via the system.
    private var urlsSection: some View {
        detailSection(
            title: String(localized: "URLs", bundle: .module),
            symbol: "link"
        ) {
            ForEach(
                Array(urls.enumerated()),
                id: \.offset
            ) { _, field in
                contactMethod(field, fallback: String(localized: "URL", bundle: .module)) {
                    if let url = URL(string: field.value),
                       ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                        Button {
                            openURL(url)
                        } label: {
                            Text(field.value)
                                .brevFont(.body)
                                .foregroundStyle(theme.semanticAccent.color)
                            #if os(iOS)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            #endif
                        }
                        .buttonStyle(.plain)
                    } else {
                        fieldText(field.value)
                    }
                }
            }
        }
    }

    /// Labeled dates — birthday/anniversary/custom rendered locally.
    private var datesSection: some View {
        detailSection(
            title: String(localized: "Dates", bundle: .module),
            symbol: "calendar"
        ) {
            ForEach(
                Array(contact.dates.enumerated()),
                id: \.offset
            ) { _, date in
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    fieldText(ContactPresentation.dateText(for: date))
                    fieldLabel(
                        date.label,
                        fallback: String(
                            localized: "Birthday",
                            bundle: .module
                        )
                    )
                }
            }
        }
    }

    /// Review-first duplicate suggestions — a candidate row opens the
    /// other record so the user compares; nothing merges itself.
    private var duplicatesSection: some View {
        detailSection(
            title: String(
                localized: "Possible Duplicates",
                bundle: .module
            ),
            symbol: "person.2"
        ) {
            ForEach(duplicates) { candidate in
                HStack(spacing: BrevSpacing.sm) {
                    VStack(
                        alignment: .leading,
                        spacing: BrevSpacing.xxs
                    ) {
                        Text(candidate.contact.displayName)
                            .brevFont(.body)
                            .foregroundStyle(theme.textPrimary.color)
                        Text(candidate.reasons.joined(separator: " · "))
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Spacer(minLength: BrevSpacing.sm)
                    if let onReviewDuplicate {
                        Button {
                            onReviewDuplicate(candidate.contact)
                        } label: {
                            Text(
                                String(
                                    localized: "Review",
                                    bundle: .module
                                )
                            )
                            .brevFont(.caption)
                            .foregroundStyle(theme.accent.color)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Text(String(
                localized:
                "Suggestions never merge contacts — review each record yourself.",
                bundle: .module
            ))
            .brevFont(.caption)
            .foregroundStyle(theme.textTertiary.color)
        }
    }

    private func photoImage(_ data: Data) -> Image? {
        #if os(macOS)
        NSImage(data: data).map { Image(nsImage: $0) }
        #else
        UIImage(data: data).map { Image(uiImage: $0) }
        #endif
    }

    // MARK: - Provenance

    private var provenanceFooter: some View {
        HStack(spacing: BrevSpacing.xs) {
            #if os(iOS)
            let source = source?.displayName == collection?.displayName ? nil : source
            #endif
            if let collection {
                Text(collection.displayName)
            }
            if collection != nil, source != nil {
                Text(verbatim: " · ")
            }
            if let source {
                Text(source.displayName)
            }
            if let providerUpdatedAt = contact.providerUpdatedAt {
                #if os(iOS)
                if collection != nil || source != nil {
                    Text(verbatim: " · ")
                }
                #else
                Text(verbatim: " · ")
                #endif
                Text(String(
                    localized:
                    "Updated \(providerUpdatedAt.formatted(.dateTime.month().day().hour().minute()))",
                    bundle: .module
                ))
            }
        }
        .brevFont(.caption)
        .foregroundStyle(theme.textTertiary.color)
    }

    // MARK: - Building blocks

    private func detailSection<Content: View>(
        title: String,
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Label(title, systemImage: symbol)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textSecondary.color)
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                content()
            }
            #if os(iOS)
            .padding(.leading, BrevSpacing.xs)
            #endif
        }
    }
}
