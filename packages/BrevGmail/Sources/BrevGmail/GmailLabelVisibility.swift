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

/// Where Gmail shows a message. A message in Trash or Spam keeps its other labels, but Gmail lists it only there.
enum GmailLabelVisibility {
    /// The labels that hide a message everywhere else.
    static let hidingLabelIDs: Set<String> = ["TRASH", "SPAM"]
    /// The same labels for use in `label_id IN (…)`.
    static let hidingLabelSQL = "('TRASH', 'SPAM')"
    /// Brev's own name for all mail outside Trash and Spam. Gmail has no such label.
    static let allMailID = "ALL_MAIL"

    /// Whether a message with `labels` is in Trash or Spam.
    static func isHidden(_ labels: some Sequence<String>) -> Bool {
        labels.contains(where: hidingLabelIDs.contains)
    }

    /// The labels that list a message with `labels`, without `ALL_MAIL`.
    static func listedLabelIDs(_ labels: some Collection<String>) -> Set<String> {
        isHidden(labels) ? hidingLabelIDs.intersection(labels) : Set(labels)
    }

    /// Whether the label or `ALL_MAIL` with `labelID` lists a message with `labels`.
    static func lists(_ labels: some Collection<String>, under labelID: String) -> Bool {
        if labelID.uppercased() == allMailID { return !isHidden(labels) }
        return labels.contains(labelID) && (hidingLabelIDs.contains(labelID) || !isHidden(labels))
    }
}
