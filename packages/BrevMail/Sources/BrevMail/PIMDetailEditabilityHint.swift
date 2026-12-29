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
import Foundation

/// A server restriction cannot be lifted by changing Brev's editing preference.
enum PIMDetailEditabilityHint {
    static func text(
        source: PIMSource?,
        collection: PIMCollection?,
        editActionsAvailable: Bool
    ) -> String? {
        guard !editActionsAvailable, let source, collection?.isReadOnly == true else { return nil }
        return switch source.kind {
        case .calendar: String(localized: "This calendar can only be viewed, not changed.", bundle: .module)
        case .contacts: String(localized: "This address book can only be viewed, not changed.", bundle: .module)
        case .tasks: String(localized: "This list can only be viewed, not changed.", bundle: .module)
        }
    }
}
