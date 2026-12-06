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
import BrevThemes
import Foundation

/// Which category colour identifies a mailbox type, a label or an account (#405).
///
/// Lives in BrevSettings so the mail window and Settings give one account, or
/// one mailbox type, the same colour.
///
/// Colour carries identity only. Read state, selection and status keep their
/// own tokens, so a coloured icon never doubles as a warning.
public enum MailIdentityColorPolicy {
    /// The colour of a system mailbox; nil keeps custom folders neutral so the
    /// coloured rows stay the ones you navigate by.
    public static func category(for role: FolderRole) -> BrevCategoryColor? {
        switch role {
        case .inbox: .blue
        case .sent: .green
        case .drafts: .teal
        case .trash: .red
        case .spam: .orange
        case .archive, .allMail: .purple
        case .snoozed, .scheduled: .pink
        case .starred: .yellow
        case .custom: nil
        }
    }

    /// The colour of a built-in Smart View icon on macOS; nil keeps custom
    /// saved searches neutral so built-in views and mailbox folders share one
    /// scannable colour language while reserving red exclusively for deletion.
    public static func smartViewCategory(for id: String) -> BrevCategoryColor? {
        switch id {
        case "today": .blue
        case "flagged": .yellow
        case "snoozed": .pink
        case "done": .green
        case "vip": .orange
        case "subscriptions": .purple
        case "waiting": .teal
        case "all-attachments": .blue
        default: nil
        }
    }

    /// A label's colour, fixed by its lowercased name.
    ///
    /// FNV-1a rather than `hashValue`, whose seed changes on every launch;
    /// folding the high half in spreads short names across all eight slots.
    public static func labelCategory(for label: String) -> BrevCategoryColor {
        var hash: UInt32 = 0x811C_9DC5
        for byte in label.lowercased().utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        let folded = (hash >> 16) ^ hash
        let cases = BrevCategoryColor.allCases
        return cases[Int(folded % UInt32(cases.count))]
    }

    /// The colour of an account as the sidebar shows it: a mailbox source,
    /// by its position in the sidebar. Keyed by source rather than account
    /// because one account can hold several mailboxes that the sidebar lists
    /// as separate accounts. Nil with a single source, where a colour would
    /// tell nothing apart.
    public static func sourceCategory<ID: Hashable>(sourceID: ID, orderedSourceIDs: [ID]) -> BrevCategoryColor? {
        var seen = Set<ID>()
        let sources = orderedSourceIDs.filter { seen.insert($0).inserted }
        guard sources.count > 1, let position = sources.firstIndex(of: sourceID) else { return nil }
        let order = BrevCategoryColor.accountOrder
        return order[position % order.count]
    }
}

/// The account cards at the top of the macOS sidebar (#405).
public enum SidebarAccountCardPresentation {
    /// One account needs no switcher, and past four the cards would push the
    /// mailboxes down a short window; the account headers stay either way.
    public static func showsCards(accountCount: Int) -> Bool {
        (2 ... 4).contains(accountCount)
    }

    /// The card's short name: the qualifier in "Name (work)" when there is
    /// one, since accounts often share the owner's name; otherwise the name,
    /// and the address when the name is blank.
    public static func shortLabel(title: String, email: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix(")"),
           let open = trimmed.lastIndex(of: "(") {
            let qualifier = trimmed[trimmed.index(after: open) ..< trimmed.index(before: trimmed.endIndex)]
                .trimmingCharacters(in: .whitespaces)
            if !qualifier.isEmpty {
                return qualifier.prefix(1).uppercased() + qualifier.dropFirst()
            }
        }
        return trimmed.isEmpty ? email : trimmed
    }
}
