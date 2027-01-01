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
import Contacts
import Foundation

/// Presentation strings for cached contacts (ADR-0072 browsing).
///
/// Pure functions over `PIMContact` so the list and detail surfaces share
/// one formatting contract and stay testable without rendering a view.
public enum ContactPresentation {
    /// Up-to-two-letter monogram for the avatar fallback: first letters
    /// of given + family name, else the display name's leading words.
    public static func initials(for contact: PIMContact) -> String {
        let letters = [contact.givenName, contact.familyName]
            .compactMap { $0?.first(where: { !$0.isWhitespace }) }
            .map { String($0).uppercased() }
        if !letters.isEmpty {
            return letters.joined()
        }
        let words = contact.displayName
            .split(separator: " ")
            .prefix(2)
            .compactMap { $0.first }
            .map { String($0).uppercased() }
        if !words.isEmpty {
            return words.joined()
        }
        return String(localized: "contact.unknown", bundle: .module)
    }

    /// Prefer role and organization. Omit the fallback when the detail already shows email and phone.
    public static func subtitle(for contact: PIMContact, includesContactMethods: Bool = true) -> String? {
        let name = contact.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        func distinct(_ field: String?) -> String? {
            guard let value = field?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, value.localizedCaseInsensitiveCompare(name) != .orderedSame else { return nil }
            return value
        }
        let parts = [contact.jobTitle, contact.organization].compactMap(distinct)
        if let first = parts.first {
            return parts.count == 2 && first.localizedCaseInsensitiveCompare(parts[1]) != .orderedSame
                ? parts.joined(separator: " · ") : first
        }
        guard includesContactMethods else { return nil }
        return (contact.emails + contact.phones).lazy.compactMap { distinct($0.value) }.first
    }

    /// Localizes standard field types while preserving custom labels.
    public static func fieldLabel(
        _ label: String?,
        fallback: String
    ) -> String {
        guard let label, !label.isEmpty else { return fallback }
        switch label.lowercased() {
        case "work":
            return String(localized: "Work", bundle: .module)
        case "home":
            return String(localized: "Home", bundle: .module)
        case "mobile", "cell":
            return String(localized: "Mobile", bundle: .module)
        case "fax":
            return String(localized: "Fax", bundle: .module)
        case "pager":
            return String(localized: "Pager", bundle: .module)
        case "homepage":
            return String(localized: "Home page", bundle: .module)
        case "profile":
            return String(localized: "Profile", bundle: .module)
        case "birthday":
            return String(localized: "Birthday", bundle: .module)
        case "anniversary":
            return String(localized: "Anniversary", bundle: .module)
        case "main":
            return String(localized: "Main", bundle: .module)
        case "other":
            return String(localized: "Other", bundle: .module)
        default:
            return label
        }
    }

    /// Display text for a labeled date — month + day only when the
    /// date carries no year.
    public static func dateText(for date: PIMContactDate) -> String {
        var components = DateComponents()
        components.year = date.year
        components.month = date.month
        components.day = date.day
        guard let value = Calendar.current.date(from: components) else {
            return ""
        }
        if date.year == nil {
            return value.formatted(.dateTime.month().day())
        }
        return value.formatted(.dateTime.month().day().year())
    }

    /// One-line postal address for list/detail display.
    public static func addressText(for address: PIMContactAddress) -> String {
        [
            address.street,
            address.city,
            address.region,
            address.postalCode,
            address.country,
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        .joined(separator: ", ")
    }

    /// The address on lines of its own, in the order used where the contact lives.
    static func mailingText(for address: PIMContactAddress) -> String {
        let postal = CNMutablePostalAddress()
        postal.street = address.street ?? ""
        postal.city = address.city ?? ""
        postal.state = address.region ?? ""
        postal.postalCode = address.postalCode ?? ""
        postal.country = address.country ?? ""
        return CNPostalAddressFormatter.string(from: postal, style: .mailingAddress)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Alphabetical section key for a contact — the display name's first
    /// letter uppercased, or "#" for contacts starting with a non-letter.
    public static func sectionKey(for contact: PIMContact) -> String {
        guard let first = contact.displayName.first(where: { !$0.isWhitespace }), first.isLetter else { return "#" }
        return String(first).localizedUppercase
    }

    /// The local-only search corpus — names, nickname, organization,
    /// title, emails, phones. Provider payloads are never searched here.
    public static func searchableText(of contact: PIMContact) -> String {
        var fields = [contact.displayName]
        if let given = contact.givenName { fields.append(given) }
        if let family = contact.familyName { fields.append(family) }
        if let nickname = contact.nickname { fields.append(nickname) }
        if let organization = contact.organization {
            fields.append(organization)
        }
        if let jobTitle = contact.jobTitle { fields.append(jobTitle) }
        fields.append(contentsOf: contact.emails.map(\.value))
        fields.append(contentsOf: contact.phones.map(\.value))
        fields.append(contentsOf: contact.urls.map(\.value))
        return fields.joined(separator: "\n")
    }

    /// Whether a contact matches a trimmed, case- and
    /// diacritic-insensitive query across the cached fields.
    public static func matches(_ contact: PIMContact, query: String) -> Bool {
        guard let query = ContactSearchQuery(query) else { return true }
        return ContactSearchText(contact).matches(query)
    }
}

/// A search query prepared once for every contact it is compared with.
struct ContactSearchQuery {
    fileprivate let text: String
    fileprivate let isASCII: Bool
    /// Whether `NSString` finds every match that `String` does. It does for Latin letters, except that
    /// `String` lets "ß" match more.
    fileprivate let allowsQuickCheck: Bool

    /// Nil when the query is blank and so matches every contact.
    init?(_ query: String) {
        text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        isASCII = text.utf8.allSatisfy { $0 < 0x80 }
        allowsQuickCheck = text.unicodeScalars.allSatisfy {
            (0x20 ... 0x7E).contains($0.value) || ((0xC0 ... 0x17F).contains($0.value) && $0 != "ß")
        }
    }
}

/// A contact's searchable text, kept between keystrokes.
///
/// Comparing a `String` is slow and most contacts don't match, so an `NSString` rules those out first.
/// It also finds parts of a combined character, such as one person in a family emoji. `String` doesn't,
/// and has the last word. Unchecked because `NSString(string:)` makes an immutable copy.
struct ContactSearchText: @unchecked Sendable {
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    private let text: String
    private let quickText: NSString
    private let isASCII: Bool

    init(_ contact: PIMContact) {
        text = ContactPresentation.searchableText(of: contact)
        quickText = NSString(string: text)
        isASCII = text.utf8.allSatisfy { $0 < 0x80 }
    }

    func matches(_ query: ContactSearchQuery) -> Bool {
        if query.allowsQuickCheck {
            guard quickText.range(of: query.text, options: Self.options).location != NSNotFound else { return false }
            if isASCII, query.isASCII { return true }
        }
        return text.range(of: query.text, options: Self.options) != nil
    }
}
