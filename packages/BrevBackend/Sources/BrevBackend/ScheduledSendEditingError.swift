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

import Foundation

enum ScheduledSendEditingError: Error, LocalizedError {
    case busy, notFound, stagingUnavailable, invalidDate, sessionChanged, draftChanged

    var errorDescription: String? {
        switch self {
        case .busy: String(
                localized: "Another scheduled message is being sent or changed. Try again in a moment.",
                bundle: .module
            )
        case .notFound: String(localized: "This message is no longer scheduled.", bundle: .module)
        case .stagingUnavailable: String(
                localized: "Brev couldn't save the message on this device. Try again.",
                bundle: .module
            )
        case .draftChanged: String(
                localized: "This message changed after it was scheduled. Move it to Drafts, look it over and send it again.",
                bundle: .module
            )
        case .invalidDate: String(localized: "Choose another time.", bundle: .module)
        case .sessionChanged: String(
                localized: "The account was signed in again in the meantime. Try once more.",
                bundle: .module
            )
        }
    }
}
