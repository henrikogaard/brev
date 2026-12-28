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

/// The page for one cached contact (ADR-0072).
///
/// Leads with who it is and the two things people open a contact for: writing and calling. The
/// rest of the model's fields follow, then where the contact is saved. Photos show only when
/// Brev holds the bytes. Remote photo addresses are never fetched (ADR-0006). Edit and Delete
/// come from the parent when the source can be changed. Duplicate suggestions open the other
/// contact and never merge anything.
public struct ContactDetailView: View {
    @Environment(\.brevTheme) private var theme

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
    /// Shows the contact in Contacts; nil where it already is there.
    let onOpenInContacts: (() -> Void)?
    /// Review-first duplicate suggestions; empty hides the section.
    let duplicates: [ContactDuplicateSuggestions.Candidate]
    /// Opens a suggested candidate for review; nil keeps rows read-only.
    let onReviewDuplicate: ((PIMContact) -> Void)?
    /// Whether this contact has a queued offline edit waiting to sync.
    let isPendingSync: Bool

    public init(
        contact: PIMContact,
        collection: PIMCollection? = nil,
        source: PIMSource? = nil,
        groupNames: [String] = [],
        onEdit: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        onOpenInContacts: (() -> Void)? = nil,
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
        self.onOpenInContacts = onOpenInContacts
        self.duplicates = duplicates
        self.onReviewDuplicate = onReviewDuplicate
        self.isPendingSync = isPendingSync
    }

    public var body: some View {
        PIMDetailPage(
            label: String(localized: "Contact details", bundle: .module),
            onEdit: onEdit,
            deletion: deletion,
            link: PIMDeepLinkPolicy.url(forContactID: contact.id),
            linkHint: String(localized: "Copies a link that reopens this contact in Brev", bundle: .module)
        ) {
            if let onOpenInContacts {
                Button(action: onOpenInContacts) {
                    Label(String(localized: "Open in Contacts", bundle: .module), systemImage: "person.crop.circle")
                }
            }
        } header: {
            header
        } facts: {
            if let hint = PIMDetailEditabilityHint.text(
                source: source, collection: collection, editActionsAvailable: onEdit != nil || onDelete != nil
            ) {
                PIMDetailNotice(message: hint)
            }
            if !emails.isEmpty || !phones.isEmpty || !websites.isEmpty {
                PIMDetailSection { ways }
            }
            if !contact.addresses.isEmpty || !contact.dates.isEmpty || !groupNames.isEmpty {
                PIMDetailSection { personal }
            }
            if let note = contact.note, !note.allSatisfy(\.isWhitespace) {
                PIMDetailSection(String(localized: "Notes", bundle: .module)) { PIMDetailNotes(text: note) }
            }
            if !duplicates.isEmpty {
                PIMDetailSection(String(localized: "Possible Duplicates", bundle: .module)) { duplicateRows }
            }
            if PIMDetailOrigin.text(collection: collection, source: source) != nil {
                PIMDetailSection {
                    PIMDetailOrigin(
                        label: String(localized: "Saved in", bundle: .module), collection: collection, source: source
                    )
                }
            }
        }
    }

    private var deletion: PIMDeletion? {
        onDelete.map { onDelete in
            PIMDeletion(
                question: String(localized: "Delete this contact?", bundle: .module),
                message: source.map {
                    String(localized: "The contact is also deleted from \($0.displayName).", bundle: .module)
                },
                choices: [.init(title: String(localized: "Delete Contact", bundle: .module), perform: onDelete)]
            )
        }
    }

    // MARK: - Header

    #if os(iOS)
    private var header: some View {
        VStack(spacing: BrevSpacing.md) {
            VStack(spacing: BrevSpacing.xs) {
                portrait(diameter: 88)
                names.multilineTextAlignment(.center)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: BrevSpacing.sm) { quickActions }
        }
        .frame(maxWidth: .infinity)
    }
    #else
    private var header: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            HStack(spacing: BrevSpacing.md) {
                portrait(diameter: 60)
                names
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: BrevSpacing.sm) { quickActions }
        }
    }
    #endif

    @ViewBuilder
    private func portrait(diameter: CGFloat) -> some View {
        if let image = contact.photoData.flatMap(photoImage) {
            image
                .resizable()
                .scaledToFill()
                .frame(width: diameter, height: diameter)
                .clipShape(Circle())
                .accessibilityHidden(true)
        } else {
            ContactMonogram(contact: contact, diameter: diameter)
        }
    }

    private var names: some View {
        VStack(alignment: nameAlignment, spacing: BrevSpacing.xxs) {
            Text(contact.displayName)
                .brevFont(.title)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let nickname = contact.nickname, !nickname.isEmpty {
                Text("“\(nickname)”", bundle: .module)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if let subtitle = ContactPresentation.subtitle(for: contact, includesContactMethods: false) {
                Text(subtitle)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isPendingSync { PIMPendingSyncBadge() }
        }
    }

    private var nameAlignment: HorizontalAlignment {
        #if os(iOS)
        .center
        #else
        .leading
        #endif
    }

    @ViewBuilder
    private var quickActions: some View {
        PIMQuickAction(
            title: String(localized: "Mail", bundle: .module), symbol: "envelope",
            targets: targets(emails, url: PIMDetailText.mailURL)
        )
        PIMQuickAction(
            title: String(localized: "Call", bundle: .module), symbol: "phone",
            targets: targets(phones, url: PIMDetailText.callURL)
        )
    }

    /// Two entries can hold the same address, and a menu needs each once.
    private func targets(_ fields: [PIMContactField], url: (String) -> URL?) -> [PIMQuickAction.Target] {
        var seen = Set<URL>()
        return fields.compactMap { field in
            guard let url = url(field.value), seen.insert(url).inserted else { return nil }
            return .init(title: field.value, url: url)
        }
    }

    private func photoImage(_ data: Data) -> Image? {
        #if os(macOS)
        NSImage(data: data).map { Image(nsImage: $0) }
        #else
        UIImage(data: data).map { Image(uiImage: $0) }
        #endif
    }

    // MARK: - Facts

    private var emails: [PIMContactField] { contact.emails.filter { !$0.value.allSatisfy(\.isWhitespace) } }
    private var phones: [PIMContactField] { contact.phones.filter { !$0.value.allSatisfy(\.isWhitespace) } }
    private var websites: [PIMContactField] { contact.urls.filter { !$0.value.allSatisfy(\.isWhitespace) } }

    @ViewBuilder
    private var ways: some View {
        fields(emails, name: String(localized: "Email", bundle: .module), url: PIMDetailText.mailURL)
        fields(phones, name: String(localized: "Phone", bundle: .module), url: PIMDetailText.callURL)
        fields(websites, name: String(localized: "Website", bundle: .module), url: PIMDetailText.webURL)
    }

    private func fields(_ fields: [PIMContactField], name: String, url: @escaping (String) -> URL?) -> some View {
        ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
            PIMDetailRow(ContactPresentation.fieldLabel(field.label, fallback: name), copies: field.value) {
                PIMDetailLink(text: field.value, url: url(field.value))
                    .accessibilityHint(name)
            }
        }
    }

    @ViewBuilder
    private var personal: some View {
        ForEach(Array(contact.addresses.enumerated()), id: \.offset) { _, address in
            let text = ContactPresentation.mailingText(for: address)
            PIMDetailRow(
                ContactPresentation.fieldLabel(address.label, fallback: String(localized: "Address", bundle: .module)),
                copies: text
            ) {
                Text(verbatim: text).textSelection(.enabled)
            } accessory: {
                PIMMapsButton(place: ContactPresentation.addressText(for: address))
            }
        }
        ForEach(Array(contact.dates.enumerated()), id: \.offset) { _, date in
            PIMDetailRow(
                ContactPresentation.fieldLabel(date.label, fallback: String(localized: "Birthday", bundle: .module))
            ) {
                Text(verbatim: ContactPresentation.dateText(for: date))
            }
        }
        if !groupNames.isEmpty {
            PIMDetailRow(String(localized: "Groups", bundle: .module)) {
                Text(verbatim: groupNames.formatted(.list(type: .and)))
            }
        }
    }

    // MARK: - Duplicates

    @ViewBuilder
    private var duplicateRows: some View {
        ForEach(duplicates) { candidate in
            if let onReviewDuplicate {
                Button { onReviewDuplicate(candidate.contact) } label: { duplicateRow(candidate, opens: true) }
                    .buttonStyle(.plain)
            } else {
                duplicateRow(candidate, opens: false)
            }
        }
        Text("Brev never merges contacts by itself.", bundle: .module)
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)
    }

    private func duplicateRow(_ candidate: ContactDuplicateSuggestions.Candidate, opens: Bool) -> some View {
        HStack(spacing: BrevSpacing.md) {
            ContactMonogram(contact: candidate.contact, diameter: 28)
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(candidate.contact.displayName)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                Text(candidate.reasons.joined(separator: " · "))
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if opens {
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .foregroundStyle(theme.textTertiary.color)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
