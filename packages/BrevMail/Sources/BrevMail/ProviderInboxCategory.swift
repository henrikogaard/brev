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

/// A provider-assigned inbox tab, currently Gmail's `CATEGORY_*` system labels.
///
/// Gmail backends carry these on `MessageHeader.labels` as `\CATEGORY_SOCIAL`
/// (backslash-prefixed system form); raw IDs are accepted too. Reading them
/// uses only labels already cached on the header, never a network call.
enum ProviderInboxCategory: String, Equatable, Sendable {
    case personal = "CATEGORY_PERSONAL"
    case social = "CATEGORY_SOCIAL"
    case promotions = "CATEGORY_PROMOTIONS"
    case updates = "CATEGORY_UPDATES"
    case forums = "CATEGORY_FORUMS"

    /// The category named by one label, or nil for any other label.
    init?(label: String) {
        var normalized = label
        if normalized.hasPrefix("\\") { normalized.removeFirst() }
        self.init(rawValue: normalized.uppercased())
    }

    /// The first non-Primary category on the header, else Primary when present, else nil.
    static func category(in header: MessageHeader) -> ProviderInboxCategory? {
        let found = header.labels.compactMap(ProviderInboxCategory.init(label:))
        return found.first { $0 != .personal } ?? found.first
    }
}
