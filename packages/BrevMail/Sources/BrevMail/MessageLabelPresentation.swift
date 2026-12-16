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
import Foundation

/// The label chips a message row shows: the first few user labels plus a
/// "+N" overflow count.
struct MessageLabelRowChips: Equatable, Sendable {
    let visible: [String]
    let overflowCount: Int
    let all: [String]

    init(visible: [String], overflowCount: Int, all: [String]? = nil) {
        self.visible = visible
        self.overflowCount = overflowCount
        self.all = all ?? visible
    }
}

/// Pure presentation rules for provider labels (`MessageHeader.labels`).
///
/// System labels (`\Inbox`, `\Important`, `\Starred`, …) already surface
/// through folders and flags, so only user labels are shown or offered.
enum MessageLabelPresentation {
    /// Default number of chips a list row shows before collapsing to "+N".
    static let rowChipLimit = 2

    /// Raw provider system label identifiers that should never surface as user
    /// chips even if a backend or fixture supplies unnormalized Gmail IDs.
    private static let rawSystemLabelIDs: Set<String> = [
        "INBOX",
        "IMPORTANT",
        "SENT",
        "DRAFT",
        "DRAFTS",
        "TRASH",
        "SPAM",
        "STARRED",
        "UNREAD",
        "CHAT",
        "ALL_MAIL",
        "SNOOZED",
        "SCHEDULED",
    ]

    /// True for provider system labels (backslash-prefixed normalized labels
    /// such as `\Inbox` as well as raw Gmail system IDs like `INBOX` and
    /// `CATEGORY_*`).
    static func isSystemLabel(_ label: String) -> Bool {
        if label.hasPrefix("\\") {
            return true
        }
        let upper = label.uppercased()
        return rawSystemLabelIDs.contains(upper) || upper.hasPrefix("CATEGORY_")
    }

    /// User labels in server order.
    static func displayLabels(from labels: [String]) -> [String] {
        labels.filter { !isSystemLabel($0) }
    }

    /// The row chip set: up to `limit` user labels plus the overflow count.
    static func rowChips(from labels: [String], limit: Int = rowChipLimit) -> MessageLabelRowChips {
        let display = displayLabels(from: labels)
        let visible = Array(display.prefix(max(limit, 0)))
        return MessageLabelRowChips(visible: visible, overflowCount: display.count - visible.count, all: display)
    }

    /// Labels a user can apply, derived from the folder list: Gmail exposes
    /// each user label as a mailbox whose path is the label name. Role folders
    /// and the `[Gmail]` system tree are excluded; sorted case-insensitively.
    ///
    /// The name is built from folder names along the parent chain, not taken
    /// from the folder ID: Gmail over IMAP uses the path as the ID, but the
    /// Gmail API backend uses opaque label IDs such as `Label_7`, while
    /// `MessageHeader.labels` always carries names.
    static func candidateLabels(from folders: [Folder]) -> [String] {
        let folderByID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return folders
            .filter { $0.role == .custom && !isGmailSystemTree($0.id) }
            .map { labelName(of: $0, folderByID: folderByID) }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The full `Parent/Child` label name of `folder`, stopping at a missing or repeated parent.
    private static func labelName(of folder: Folder, folderByID: [Folder.ID: Folder]) -> String {
        // An IMAP folder ID is already the label path, even when its parent is not listed.
        if folder.id == folder.name || folder.id.hasSuffix("/" + folder.name) { return folder.id }
        var names = [folder.name]
        var visited: Set<Folder.ID> = [folder.id]
        var parentID = folder.parentID
        while let id = parentID, visited.insert(id).inserted, let parent = folderByID[id] {
            names.append(parent.name)
            parentID = parent.parentID
        }
        return names.reversed().joined(separator: "/")
    }

    private static func isGmailSystemTree(_ folderID: Folder.ID) -> Bool {
        folderID.hasPrefix("[Gmail]") || folderID.hasPrefix("[Google Mail]")
    }

    /// The Labels menu shows when there are labels to toggle or when the
    /// provider can create one.
    static func showsLabelMenu(candidateCount: Int, canCreate: Bool) -> Bool {
        candidateCount > 0 || canCreate
    }
}

/// Creates a label from the message Labels menu so it can be applied at once.
enum MessageLabelCreation {
    /// Creates a top-level label named `rawName` (trimmed) and returns the name
    /// to apply to the message, or nil when the trimmed name is empty. Labels
    /// are referenced by name on messages, matching `MessageHeader.labels`.
    static func createTopLevelLabel(
        named rawName: String,
        sourceID: MailSourceID,
        catalog: any ProviderLabelCatalogManaging
    ) async throws -> String? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return try await catalog.createLabel(name: name, parentID: nil, sourceID: sourceID).name
    }
}
